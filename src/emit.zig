//! Zig code generation.
//!
//! Lowers the semantic IR (`docs/internals/INTERNALS.md`) of one checked module to Zig
//! 0.17 source. The program has already passed sema and ownership
//! checking; this pass only chooses a representation, and it
//! reads everything it needs to know about names and types through
//! `Facts` (`facts.zig`): which symbol a name denotes, whether a `set`
//! declares or reassigns, the type of every expression, and the storage
//! the plan decided.
//!
//! - A binding is `const` unless it is reassigned, written through
//!   (`!x`, `x.f = ...`), owns what it holds (`Binding.drop`, whose
//!   methods take `*Self`), or has a compile-time-known initializer,
//!   which Zig would otherwise fold at compile time.
//! - A resource binding (`*T`, `~T`, a value with drop glue, or an
//!   optional of one) is dropped at scope exit by a `defer`. When the
//!   binding may be moved, dropped, or returned, the defer tests a
//!   `__rig_alive_<name>` flag, and the consuming site clears it. A
//!   field a use may move out of it (`Facts.fieldMoves`) has a flag of
//!   its own, and the drop takes only the fields still held
//!   (`rig.dropParts`).
//! - `!T` parameters, `!@` selves, and write-view bindings are
//!   pointers; reads go through `.*`.
//! - Every Rig name is written with `rig.writeZigIdent` (`ident`), the
//!   one place a Rig name becomes a Zig name; a local that would shadow
//!   another visible Zig name, compared as Zig names, is renamed.
//!
//! Anything the emitter cannot lower is an internal error: sema must
//! reject it first.

const std = @import("std");
const parser = @import("parser.zig");
const rig = @import("rig.zig");
const runtime_names = @import("names.zig");
const rt = runtime_names.rt;
const facts = @import("facts.zig");
const Facts = facts.Facts;
const Wide = facts.Wide;
const diag = @import("diag.zig");
const nametable = @import("nametable.zig");

const Sexp = parser.Sexp;
const ir = parser.ir;

/// The runtime shipped with every emitted program: `src/runtime.zig`,
/// written byte for byte next to the emitted modules, which import it
/// as `rig`. A batch (`rig batch`) writes it once, as the Zig module
/// `runtime_module` every program of the batch imports.
pub const runtime_filename = "rig/runtime.zig";
pub const runtime_module = "rig";
pub const runtime_source = @embedFile("runtime.zig");

/// What an emitted `$embed` writes, inside a string literal, before the
/// file's place, for the absolute path of the directory of the module
/// that holds it: `rig` writes that path in its stead as it writes the
/// package (`writePackage`), so the package's text, which its build is
/// keyed by, does not depend on where it is written. Zig reads the text
/// as two zero bytes about a word, which no path holds.
pub const embed_dir_mark = "\\u{0}rig-package\\u{0}/";

/// The byte around each site's mark (`Emitter.markSite`): a zero byte,
/// which Zig source never holds, so a mark is never taken for code.
pub const site_mark: u8 = 0;

/// The byte each line's mark starts with (`Emitter.enterLine`): another
/// byte Zig source never holds. A line's mark stands before the Zig of
/// each statement, call, `panic`, and function's head, and after it, for
/// the place it stands in, and is the byte and the Rig line and column
/// (`MarkedPlace.Bytes`); line 0 ends the code with a Rig place, as a
/// function ends.
pub const line_mark: u8 = 1;
/// The byte a line's mark starts with where its file and function are not
/// those of the mark before it: after the place come the file and
/// ` in NAME`, tab apart, and the byte again.
pub const named_mark: u8 = 2;

/// A Rig line and column, as a line's mark holds them.
const MarkedPlace = struct {
    line: u32 = 0,
    col: u32 = 0,

    /// Seven bits to a byte, the lowest first, each byte above any the
    /// scan for marks stops at: four of the line, three of the column.
    const Bytes = [7]u8;

    fn bytes(p: MarkedPlace) Bytes {
        const bits = @as(u64, @min(p.line, (1 << 28) - 1)) | @as(u64, @min(p.col, (1 << 21) - 1)) << 28;
        var out: Bytes = undefined;
        inline for (&out, 0..) |*b, i| b.* = 0x80 | @as(u8, @as(u7, @truncate(bits >> 7 * i)));
        return out;
    }

    fn of(b: *const Bytes) MarkedPlace {
        var bits: u64 = 0;
        inline for (b, 0..) |x, i| bits |= @as(u64, x & 0x7f) << 7 * i;
        return .{ .line = @intCast(bits & ((1 << 28) - 1)), .col = @intCast(bits >> 28) };
    }
};

/// A module's Zig, `text`, without its site and line marks
/// (`Emitter.markSite`, `Emitter.enterLine`), its sites, and its lines,
/// the last two as a Zig string literal holds them. The sites are a line
/// `L:C file.rig:L:C` for each, the line and column in the Zig of the
/// `try` or `return` after the mark, then the Rig place. The lines are
/// one for each line's mark, in the order of the Zig, its line counted
/// from the one before it: `N:C l:c` for a place at `l:c` of the Rig,
/// `N:C` for the end of code with a Rig place, and, before the first in
/// a file or function, `=file.rig` and ` in NAME`, tab apart, which the
/// lines after it are in, the file left out where it is the one named
/// before; of two marks with no code between them, the
/// second. `rig` takes the marks out as it writes the package, after the
/// last change to the text (`writePackage`), and the module carries its
/// sites and lines in a table (`writeSiteTable`), where the runtime finds
/// the places of a failure's trace (`rig.writeTrace`) and of a panic's
/// frames (`rig.writePanicTrace`). A text with no marks is itself, with
/// neither.
///
/// Every debug build runs it on every module, so it reads the text once,
/// a block of bytes at a time, and copies the short runs between marks a
/// block at a time too.
pub fn placeSites(allocator: std.mem.Allocator, text: []const u8) error{OutOfMemory}!struct { zig: []const u8, sites: []const u8, lines: []const u8 } {
    // The room after the text takes the whole block a run's copy ends in.
    const zig = try allocator.alloc(u8, text.len + run_block);
    var sites: std.ArrayList(u8) = .empty;
    var lines: std.ArrayList(u8) = .empty;
    // How much of `zig` is written, from the text before `at`.
    var len: usize = 0;
    var at: usize = 0;
    var line: u32 = 1;
    // Where the current line starts in the Zig.
    var line_start: usize = 0;
    // Where the mark the scan is in starts, after its first byte, or 0.
    var open: usize = 0;
    // The file and function the last mark is in, and the one the lines
    // written last are in, with the last one's line.
    var in: []const u8 = "";
    var written: WrittenLine = .{};
    // The last line's mark, written once code follows it.
    var held: ?HeldMark = null;

    const Block = @Vector(64, u8);
    const last_block = text.len -| 63;
    var base: usize = 0;
    while (base < text.len) : (base += 64) {
        var hits: u64 = 0;
        if (base < last_block) {
            const b: Block = text[base..][0..64].*;
            const none: Block = @splat(0);
            const one: Block = @splat(1);
            const hit = @select(u8, b <= @as(Block, @splat(named_mark)), one, none) | @select(u8, b == @as(Block, @splat('\n')), one, none);
            hits = @bitCast(hit != none);
        } else for (text[base..], 0..) |c, i| {
            if (c <= named_mark or c == '\n') hits |= @as(u64, 1) << @intCast(i);
        }
        while (hits != 0) : (hits &= hits - 1) {
            const i = base + @ctz(hits);
            const c = text[i];
            if (c == '\n') {
                // A line break in a mark's name is none of the Zig's.
                if (open != 0) continue;
                line += 1;
                line_start = len + (i + 1 - at);
                continue;
            }
            if (open == 0) {
                copyRun(zig[len..], text[at..], i - at);
                len += i - at;
                at = i + 1;
                if (c != line_mark) open = at;
                if (c == site_mark) continue;
                if (held) |*h| if (holdsCode(zig[h.at..len])) try writeLine(allocator, &lines, &written, h);
                const place: *const MarkedPlace.Bytes = text[at..][0..@sizeOf(MarkedPlace.Bytes)];
                at += place.len;
                held = .{ .line = line, .column = @intCast(len - line_start + 1), .place = .of(place), .in = in, .at = len };
                continue;
            }
            // The end of a mark that holds text, from `at` for a named one.
            const body = text[if (c == site_mark) open else at..i];
            open = 0;
            at = i + 1;
            if (c == site_mark) {
                try writeSite(allocator, &sites, line, @intCast(len - line_start + 1), body);
                continue;
            }
            in = body;
            held.?.in = in;
        }
    }
    std.debug.assert(open == 0);
    @memcpy(zig[len..][0 .. text.len - at], text[at..]);
    len += text.len - at;
    if (held) |*h| try writeLine(allocator, &lines, &written, h);
    return .{ .zig = zig[0..len], .sites = sites.items, .lines = lines.items };
}

/// A line's mark `placeSites` has read: its line and column in the Zig,
/// its Rig place (line 0, for the end of code with one) and the file and
/// function it is in, and where in the Zig it stands.
const HeldMark = struct { line: u32, column: u32, place: MarkedPlace, in: []const u8, at: usize };

/// The last of the lines written: the Zig line it names, the file and
/// function it is in, and the file alone.
const WrittenLine = struct { line: u32 = 0, in: []const u8 = "", file: []const u8 = "" };

/// The bytes `copyRun` copies at once.
const run_block = 64;

/// Copy the first `n` bytes of `from` to `to`, a short run in one block:
/// the bytes after it are written over later.
inline fn copyRun(to: []u8, from: []const u8, n: usize) void {
    if (n <= run_block and from.len >= run_block and to.len >= run_block) {
        to[0..run_block].* = from[0..run_block].*;
    } else @memcpy(to[0..n], from[0..n]);
}

/// Whether Zig `text` holds a token that code can stand at: more than
/// space, and what ends a call, a statement, or a block.
inline fn holdsCode(text: []const u8) bool {
    for (text) |c| switch (c) {
        ' ', '\n', ')', ';', '}' => {},
        else => return true,
    };
    return false;
}

/// The most bytes of one of `placeSites`'s lines: two places, a space,
/// and `\\n`.
const line_room = 2 * place_max + 3;

/// A line of `placeSites`'s lines, for mark `h`, after the line that
/// names its file and function when the one before it, `last`, is in
/// another.
fn writeLine(allocator: std.mem.Allocator, lines: *std.ArrayList(u8), last: *WrittenLine, h: *const HeldMark) error{OutOfMemory}!void {
    if (h.place.line > 0 and h.in.ptr != last.in.ptr) {
        if (!std.mem.eql(u8, h.in, last.in)) {
            const tab = std.mem.findScalar(u8, h.in, '\t').?;
            const file = h.in[0..tab];
            try lines.append(allocator, '=');
            if (!std.mem.eql(u8, file, last.file)) try appendZigText(allocator, lines, file);
            last.file = file;
            try lines.appendSlice(allocator, "\\t");
            try appendZigText(allocator, lines, h.in[tab + 1 ..]);
            try lines.appendSlice(allocator, "\\n");
        }
        last.in = h.in;
    }
    try lines.ensureUnusedCapacity(allocator, line_room);
    const to = lines.unusedCapacitySlice()[0..line_room];
    var n = lineColText(to, 0, h.line - last.line, h.column);
    last.line = h.line;
    if (h.place.line > 0) {
        to[n] = ' ';
        n = lineColText(to, n + 1, h.place.line, h.place.col);
    }
    to[n..][0..2].* = "\\n".*;
    lines.items.len += n + 2;
}

/// `text`, as a Zig string literal holds it.
fn appendZigText(allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) error{OutOfMemory}!void {
    // Most needs no escape: looked for in every byte, which is one pass of
    // a vector's blocks.
    var escapes: u8 = 0;
    for (text) |c| escapes |= @intFromBool(c < ' ') | @intFromBool(c == 0x7f) | @intFromBool(c == '"') | @intFromBool(c == '\\');
    if (escapes != 0) return out.print(allocator, "{f}", .{std.zig.fmtString(text)});
    try out.appendSlice(allocator, text);
}

/// A line of `placeSites`'s sites, for a mark with body `body`.
fn writeSite(allocator: std.mem.Allocator, sites: *std.ArrayList(u8), line: u32, column: u32, body: []const u8) error{OutOfMemory}!void {
    var buf: [place_max]u8 = undefined;
    const n = lineColText(&buf, 0, line, column);
    try sites.print(allocator, "{s} {f}\\n", .{ buf[0..n], std.zig.fmtString(body) });
}

/// The most bytes `lineColText` writes.
const place_max = 2 * 10 + 1;

/// Write `L:C` at `from` of `to`; where it ends.
fn lineColText(to: []u8, from: usize, line: u32, column: u32) usize {
    const colon = decimal(to, from, line);
    to[colon] = ':';
    return decimal(to, colon + 1, column);
}

/// Write `n` at `from` of `to`; where it ends.
inline fn decimal(to: []u8, from: usize, n: u32) usize {
    if (n < 10) {
        to[from] = '0' + @as(u8, @intCast(n));
        return from + 1;
    }
    if (n < 100) {
        to[from..][0..2].* = .{ '0' + @as(u8, @intCast(n / 10)), '0' + @as(u8, @intCast(n % 10)) };
        return from + 2;
    }
    const end = from + @as(usize, if (n < 1000) 3 else if (n < 10000) 4 else std.math.log10_int(n) + 1);
    var rest = n;
    var i = end;
    while (i > from) {
        i -= 1;
        to[i] = '0' + @as(u8, @intCast(rest % 10));
        rest /= 10;
    }
    return end;
}

/// The table of a module's `sites` and `lines`, as `placeSites` gives
/// them, written at its end, after every line they name: the text of
/// each, and a function of the module's whose address the debug
/// information names the module's file by, which a trace's addresses are
/// matched against (`rig.SiteTable`). So the places travel with the
/// executable. Only a debug build that keeps its debug information reads
/// it, and `rig build` writes it for no other (`Emitter.places`).
pub fn writeSiteTable(w: *Writer, sites: []const u8, lines: []const u8) Writer.Error!void {
    try w.writeAll("\nfn __rig_sites_anchor() callconv(.c) void {}\npub const " ++ runtime_names.decl(.sites) ++ ": " ++ rt(.SiteTable) ++ " = .{ .anchor = &__rig_sites_anchor, .text = \"");
    try w.writeAll(sites);
    try w.writeAll("\", .lines = \"");
    try w.writeAll(lines);
    try w.writeAll("\" };\n");
}

/// The runtime's tasks (`src/tasks.zig`), written beside it.
pub const tasks_filename = "rig/tasks.zig";
pub const tasks_source = @embedFile("tasks.zig");
/// The scheduler (`src/sched.zig`), written beside the runtime too.
pub const sched_filename = "rig/sched.zig";
pub const sched_source = @embedFile("sched.zig");

/// The allocator of release builds (`src/alloc.zig`), written beside the
/// runtime too.
pub const alloc_filename = "rig/alloc.zig";
pub const alloc_source = @embedFile("alloc.zig");

/// Sockets and the HTTP server (`src/net.zig`), written beside the runtime too.
pub const net_filename = "rig/net.zig";
pub const net_source = @embedFile("net.zig");
/// Tables (`src/table.zig`), written beside the runtime.
pub const table_filename = "rig/table.zig";
pub const table_source = @embedFile("table.zig");
/// The table behind `Map` and `Set` (`src/ordered.zig`), written beside
/// the runtime.
pub const ordered_filename = "rig/ordered.zig";
pub const ordered_source = @embedFile("ordered.zig");
/// The table behind `HashMap` and `HashSet` (`src/unordered.zig`),
/// written beside the runtime.
pub const unordered_filename = "rig/unordered.zig";
pub const unordered_source = @embedFile("unordered.zig");
/// Float formatting and parsing (`src/fp/`, Zig's coming
/// `std.fmt.float`, vendored), written beside the runtime.
pub const fp_files = [_]struct { path: []const u8, source: []const u8 }{
    .{ .path = "rig/fp/fp.zig", .source = @embedFile("fp/fp.zig") },
    .{ .path = "rig/fp/fp_bigint.zig", .source = @embedFile("fp/fp_bigint.zig") },
    .{ .path = "rig/fp/pow10_f64.zig", .source = @embedFile("fp/pow10_f64.zig") },
    .{ .path = "rig/fp/pow10_f128.zig", .source = @embedFile("fp/pow10_f128.zig") },
};
/// The rules of arithmetic (`src/arith.zig`) and the names
/// (`src/names.zig`) the compiler shares with the runtime, written beside
/// it.
pub const arith_filename = "rig/arith.zig";
pub const arith_source = @embedFile("arith.zig");
pub const names_filename = "rig/names.zig";
pub const names_source = @embedFile("names.zig");
/// The program's symbols, written next to the modules
/// (`src/symbols.zig`), which a module that writes one imports as
/// `__rig_sym`.
pub const symbols_filename = "__rig_symbols.zig";
/// std's chars (`std/char.zig`), as a module of std that names it holds
/// it: the package holds it there when a module pads a slot by its
/// characters (`Emitter.uses_chars`).
pub const chars_filename = "rig/std/char.zig";
/// The program's error glue: the size of its largest error member's
/// fields, and their drop, clone, `==`, and print (`writeErrorGlue`).
pub const errors_filename = "__rig_errors.zig";

/// A module of the program, for `writeErrorGlue`: its facts and the file
/// the glue imports it by.
pub const GlueModule = struct { facts: Facts, path: []const u8 };

/// `__rig_errors.zig`: one `Glue` for the whole program, which every
/// error with fields is read through (`rig.error_glue`): drop, clone,
/// `==`, and print of member `code`'s fields, each a switch on the code.
/// The root module names it in its `Config` (`error_glue`).
pub fn writeErrorGlue(a: std.mem.Allocator, w: *Writer, mods: []const GlueModule, runtime_path: []const u8) !void {
    try w.print("const std = @import(\"std\");\nconst rig = @import(\"{s}\");\n", .{runtime_path});
    const Member = struct { module: usize, set: []const u8, name: []const u8, facts: Facts, compares: facts.MemberCompares, text: bool };
    var members: std.ArrayList(Member) = .empty;
    for (mods, 0..) |m, i| {
        var used = false;
        for (m.facts.symbols.items) |sym| {
            if (!sym.flags.error_set or sym.error_parts != null) continue;
            for (sym.fields orelse &.{}) |f| {
                if (!f.is_variant or f.payload == null or f.payload.?.len == 0) continue;
                // A member whose one field is a String: the runtime may
                // fail with it, given the text (`rig.failText`).
                const text = f.payload.?.len == 1 and f.payload.?[0].ty == m.facts.types.string_id;
                try members.append(a, .{ .module = i, .set = sym.name, .name = f.name, .facts = m.facts, .compares = m.facts.layout(.memberCompares, f), .text = text });
                used = true;
            }
        }
        if (used) try w.print("const m{d} = @import(\"{s}\");\n", .{ i, m.path });
    }
    try w.writeAll("\npub const Glue = struct {\n    const Ops = " ++ rt(.ErrorGlueOps) ++ ";\n");
    // `eql` and `hash` list only the members whose fields compare and
    // hash; the checkers let no other reach them.
    const Needs = enum { all, eq, hash, text };
    // (`marks` keeps a parameter no listed member reads from being unused.)
    const ops = [_]struct { head: []const u8, call: []const u8, other: []const u8, needs: Needs = .all, marks: []const u8 = "" }{
        .{ .head = "drop(code: anyerror, data: *" ++ rt(.ErrData) ++ ") void", .call = "drop(data)", .other = "{}" },
        .{ .head = "clone(code: anyerror, src: *const " ++ rt(.ErrData) ++ ", dst: *" ++ rt(.ErrData) ++ ") void", .call = "clone(src, dst)", .other = "{}" },
        .{ .head = "eql(code: anyerror, a: *const " ++ rt(.ErrData) ++ ", b: *const " ++ rt(.ErrData) ++ ") bool", .call = "eqlFields(a, b)", .other = "true", .needs = .eq, .marks = "_ = &a;\n        _ = &b;\n        " },
        .{ .head = "hash(code: anyerror, data: *const " ++ rt(.ErrData) ++ ") u64", .call = "hash(data)", .other = "0", .needs = .hash, .marks = "_ = &data;\n        " },
        .{ .head = "print(code: anyerror, data: *const " ++ rt(.ErrData) ++ ", w: *std.Io.Writer) std.Io.Writer.Error!void", .call = "print(" ++ rt(.errorShown) ++ "(code), data, w)", .other = "w.writeAll(" ++ rt(.errorShown) ++ "(code))" },
        .{ .head = "context(code: anyerror, data: *" ++ rt(.ErrData) ++ ", text: []const u8) void", .call = "context(data, text)", .other = "{}", .needs = .text, .marks = "_ = &data;\n        _ = &text;\n        " },
    };
    for (ops) |op| {
        try w.print("    pub fn {s} {{\n        {s}switch (code) {{\n", .{ op.head, op.marks });
        for (members.items) |m| {
            switch (op.needs) {
                .all => {},
                .eq => if (!m.compares.eq) continue,
                .hash => if (!m.compares.hash) continue,
                .text => if (!m.text) continue,
            }
            try w.writeAll("            error.");
            try writeErrorName(w, m.facts, m.set, m.name);
            try w.print(" => return Ops(m{d}.{f}).{s},\n", .{ m.module, ident(try std.fmt.allocPrint(a, "{s}__{s}", .{ m.set, m.name })), op.call });
        }
        try w.print("            else => return {s},\n        }}\n    }}\n", .{op.other});
    }
    try w.writeAll("};\n");
}
const Tag = rig.Tag;
const Writer = std.Io.Writer;
const TypeId = facts.TypeId;
const SymbolId = facts.SymbolId;

pub const Error = std.mem.Allocator.Error || Writer.Error || error{Unsupported};
const self_check = facts.self_check;

/// How a resource binding is released (`sema.ResourceKind`).
const ResourceKind = facts.ResourceKind;

/// How a binding's scope-exit drop is armed.
const Guard = enum {
    /// Not dropped here (plain data, views, captures, loop elements).
    none,
    /// Always dropped at scope exit: `defer x.dropStrong();`.
    scope,
    /// Dropped at scope exit unless consumed first.
    flag,
};

const Local = struct {
    sym: SymbolId,
    /// The Zig spelling: a renamed or escaped identifier, or a path such
    /// as `__rig_self.cap_x` for a closure capture.
    zig_name: []const u8 = "",
    ty: ?TypeId = null,
    kind: ?ResourceKind = null,
    guard: Guard = .none,
    /// `zig_name` holds a pointer to the Rig value.
    is_ptr: bool = false,
    /// A closure literal bound to a name: calls lower to `.__rig_invoke(...)`.
    stack_closure: bool = false,
    /// Name of the alive flag when `guard == .flag`.
    flag: []const u8 = "",
    /// The local of the same symbol this one hides until its scope ends.
    shadowed: ?LocalRef = null,
    /// A parameter copied into `zig_name` at the top of the body: the
    /// name the signature gives it.
    param_name: []const u8 = "",
    /// A parameter of an inlined function, bound through `rig.rt`
    /// (`emitFunPrologue`).
    launder: bool = false,
    /// The name of a parameter whose header is held in a local for the
    /// body (the storage fact `held_header`): the Zig parameter is
    /// `param_name`, and the name is bound to the local's address
    /// (`bindParamLocal`).
    held: ?Sexp = null,
    /// The fields a use may move out of it (`Facts.fieldMoves`), each a
    /// path of Rig field names, and the flag that says it is still held,
    /// which its move clears and its assignment sets (Core §5).
    parts: []const []const u8 = &.{},
    part_flags: []const []const u8 = &.{},
};

const LocalRef = struct { scope: u32, index: u32 };

/// An argument evaluated into the temporary `name`. An owned one is
/// dropped at scope exit while `flag` is set; the call clears it. With
/// `ptr`, `name` holds the address of `node`, which stays where it is.
/// What emit makes of a value on its way to it: each coercion of the
/// LIR (`facts.Coercion`), and the slot an owning temporary is kept in.
const Coerce = enum { splat, duration, erase, fail, lift, widen, view, deref, keep };

const Hoisted = struct {
    node: Sexp,
    name: []const u8,
    flag: []const u8 = "",
    ptr: bool = false,
    /// The temporary holds the value as the optional it becomes where it
    /// goes (`emitLift`), already packed: an assignment's new value.
    lifted: bool = false,
};

/// How a branch yields its value: the value itself, or the address of
/// the leaf it takes (`Emitter.emitLeafPtr`).
const Yield = enum { value, leaf_ptr };

/// The slot an owning temporary is kept in until its statement ends,
/// and the flag saying it holds one.
const TempSlot = struct {
    node: parser.NodeId,
    name: []const u8,
    /// Lowering flattened it (`lower.Module.isFlat`): its value is
    /// written into it ahead of its statement, through `pre`.
    flat: bool = false,
    pre: ?*Writer = null,
};

/// The text of a statement whose flattened temporaries are written
/// into their slots ahead of it (`Emitter.openFlat`): the writer it
/// replaced, then the assignments and the statement.
const Flat = struct {
    saved: *Writer,
    bufs: ?*[2]Writer.Allocating = null,
};

/// The slot of the copy an API object views (`sema.Erasure.copy`),
/// declared before its statement: the erased value's node, by
/// `erasedKey`, and the slot's name.
const ErasedSlot = struct {
    key: u64,
    name: []const u8,
};

/// A key of an erased value's node, a leaf's or a list's.
fn erasedKey(n: Sexp) ?u64 {
    return switch (n) {
        .src => |x| x.pos,
        .list => |l| @as(u64, l.id) | 1 << 32,
        else => null,
    };
}

/// A header being emitted (`openHeader`): the label of the block that
/// holds its temporaries' slots, if it makes any, and the slots before.
const Header = struct { label: []const u8 = "", first: usize, flat: ?Flat = null };

/// A label of the Zig a loop or labeled block is lowered to, written
/// before its construct only when a jump was written to it
/// (`openLabeled`), since Zig rejects a label nothing jumps to.
const ZigLabel = struct { name: []const u8, used: bool = false };

/// A loop, or a labeled `match` or `raw` block, that a `break` or
/// `continue` can go to, while it is emitted (docs/internals/INTERNALS.md,
/// "Loops"). A jump finds it by the construct its `JumpDest` names,
/// which the type checker resolved.
const JumpTarget = struct {
    /// The construct: the `while` or `for`, or the `match` or `raw` block.
    node: Sexp,
    /// Its Rig label, or "".
    rig_label: []const u8,
    /// Where a `break` goes: the loop's result block, or the loop.
    brk: *ZigLabel,
    /// The Zig loop, which `continue :loop` goes on with; null for a
    /// labeled block, which no `continue` names.
    loop: ?*ZigLabel = null,
    /// The body's block, which `break :body` leaves.
    body: ?*ZigLabel = null,
    /// The step's block, while the step is emitted.
    step: ?*ZigLabel = null,
    /// Where the loop's step runs; null for a loop with no step.
    step_point: ?facts.StepPoint = null,
    /// The part of the loop being emitted, which decides the Zig jump a
    /// `continue` is: `continue :loop` from the condition, `break :body`
    /// from the body, and `break :step` from the step.
    part: LoopPart = .cond,
    /// The type of a loop used as a value, whose `break` gives it one.
    value_ty: ?TypeId = null,
};

const LoopPart = enum { cond, body, step };

/// A `raw` block being emitted whose exits a debug build checks.
const RawFrame = struct {
    /// Where it starts, `file.rig:L:C`, which a failed check names.
    at: []const u8,
    /// The closures around it: a `return` in a closure inside the block
    /// leaves the closure, not the block.
    closures: u32,
    /// The jump targets around it: a jump to one of them leaves it.
    targets: usize,
    /// The `rig.RawExit` its `defer` reads, or "" when it writes no place
    /// that is checked.
    state: []const u8 = "",
    /// The text it writes that is checked as it ends.
    places: []const RawPlace = &.{},
};

/// Text a `raw` block writes, or takes, whose part that is the block's own
/// a debug build knows.
const RawPlace = struct {
    node: Sexp,
    /// Its address: a name and its fields, which run nothing.
    address: []const u8,
    /// The flag that says the local it is in still holds its value, or ""
    /// where it always does.
    alive: []const u8,
    /// Reached through a `!T` parameter: the caller's.
    param: bool,
    /// Whether it is checked where it is as the block ends.
    read: bool,
    /// The variable that holds where the block's own text starts.
    from: []const u8 = "",
};

/// A labeled construct being written into a buffer of its own, until
/// `closeLabeled` knows whether its label is used.
const Labeled = struct { label: *ZigLabel, saved: *Writer, buf: *Writer.Allocating };

const Scope = struct {
    locals: std.ArrayList(Local) = .empty,
    /// The statements whose flags were written in the scope
    /// (`Emitter.flag_names`), out of reach once it ends.
    flags: std.ArrayList(facts.NodeKey) = .empty,
};

/// A witness parameter of a method under bounds on its type's parameters:
/// the table of `api` for type parameter `sym`.
const OwnerTable = struct { sym: SymbolId, api: facts.ApiRef, name: []const u8 };

/// State for the function whose body is being emitted.
const FunState = struct {
    /// What a failure's trace names the function by (`markSite`): its
    /// name, `Type.method` for a method, `test "name"` for a test, and
    /// `a closure in NAME` for a closure.
    name: []const u8 = "",
    /// Declared return type.
    return_ty: ?TypeId = null,
    /// The function takes `__out`: it may fail with fields, which a
    /// failing `return` stores through it (errors-spec §7.1).
    has_out: bool = false,
    /// The name of the slot parameter: `__out`, and in a closure,
    /// `__out_N` by its depth, since Zig lets no parameter shadow another.
    out_name: []const u8 = "__out",
    /// `__out` is not yet marked used: the body's first line does
    /// (`_ = &__out;`), as a function that never fails with fields
    /// leaves it unread.
    out_unmarked: bool = false,
    /// `main`, which may fail with fields: it holds its own slot.
    main_slot: bool = false,
    /// Parameters to bind at the top of the body.
    params: ?Sexp = null,
    /// Compile-time parameters, bound at the top of the body as
    /// `params` are.
    tparams: Sexp = .nil,
    leak_check: bool = false,
    /// The function is emitted `inline`: its parameters are bound as
    /// run-time values (`emitFunPrologue`).
    inlined: bool = false,
    /// The function is cold (its body starts with `rarely`, or it always
    /// panics): its body starts with `@branchHint(.cold)`, which Zig
    /// takes only as the first statement.
    cold: bool = false,
    /// The `rarely` that starts the function's body (`rig.funRarely`):
    /// it writes the cold hint, and any other `rarely` the unlikely one.
    rarely: Sexp = .nil,
    /// A closure's environment parameter, when no capture is used.
    unused_env: []const u8 = "",
    /// The witness parameters of a method under bounds on its type's
    /// parameters (`W_T_Shape`), read by type at the top of its body.
    owner_witnesses: []const OwnerTable = &.{},
    /// The captures a closure called exactly once takes from its
    /// environment, bound at the top of its body as parameters are
    /// (`SemContext.recordOnceClosure`).
    once_caps: []const SymbolId = &.{},
    /// The environment of a closure its callee calls at most once, which
    /// its call marks called (`emitFunPrologue`).
    once_env: []const u8 = "",
    /// The body's first statement is still to come: it raises Zig's
    /// compile-time evaluation budget (`rig.eval_quota`).
    quota: bool = true,
    /// In a split build, the call of the unit that owns the function,
    /// which every other unit's copy makes first (`emitCut`).
    cut: []const u8 = "",
    /// What a body some of whose instances may break a rule starts with
    /// (`askedLine`).
    asked: []const u8 = "",
    /// The function is cut: its call of the owner reads every parameter,
    /// so none is discarded unused.
    cut_reads: bool = false,
    /// The function is one every cycle of calls passes through some
    /// one of: its body starts with a yield check
    /// (`Emitter.yield_checks`, `Facts.hasEntryCheck`).
    entry_check: bool = false,
    /// How many loops the code being emitted is inside.
    loops: u32 = 0,
    /// The count of turns of the outermost loop the code being emitted is
    /// inside (`Emitter.yield_checks`), which every loop in it counts
    /// down too.
    turns: ?[]const u8 = null,
};

const Nominal = struct {
    /// How `Self` is spelled: the type name, or `__rig_Self` inside a generic.
    name: []const u8,
    /// The type's name as written, which a method's sites name it by
    /// (`FunState.name`); empty in an addition's witness.
    rig_name: []const u8 = "",
    sym: SymbolId,
    /// Its methods' names, as written (`writeModuleName`) and as Zig
    /// names (`ident`, `nameTaken`), each set built once per type.
    rig_methods: std.StringHashMapUnmanaged(void),
    zig_methods: std.StringHashMapUnmanaged(void),
    /// It is held as one word, a `packed struct` (`program.decideWords`).
    word: bool = false,
};

pub const Emitter = struct {
    allocator: std.mem.Allocator,
    source: []const u8,
    w: *Writer,
    indent: u32 = 0,
    /// Generated names and other emit-lifetime allocations.
    arena: std.heap.ArenaAllocator,
    facts: Facts,
    /// The module's bodies lowered (`src/lir.zig`): every var emit writes,
    /// a binding or hidden storage, is one of theirs.
    lowered: ?facts.Lowered = null,

    scopes: std.ArrayList(Scope) = .empty,
    /// Symbol -> its innermost local in `scopes`.
    local_by_sym: std.AutoHashMapUnmanaged(SymbolId, LocalRef) = .empty,
    /// The Zig names of the locals in `scopes`, with how many locals use each.
    local_names: std.StringHashMapUnmanaged(u32) = .empty,
    /// Suffix source for generated labels, temporaries, and renames.
    counter: u32 = 0,
    /// Every module-level Zig name, which locals must not shadow.
    module_names: std.StringHashMapUnmanaged(void) = .empty,
    /// The modules whose `@import` is emitted so far: in a directory
    /// module, several files may each use one module.
    used_modules: std.AutoHashMapUnmanaged(u32, void) = .empty,
    /// `test` blocks emitted so far: the Rig name literal and the Zig function.
    tests: std.ArrayList(struct { name: []const u8, func: []const u8 }) = .empty,
    fun: FunState = .{ .quota = false },
    /// The result the `result_part` being emitted takes: `__rig_res_N[j]`,
    /// of the destructure whose target it is (`emitDestructure`).
    part_name: []const u8 = "",
    /// The fork whose record the binding being emitted made in the slot
    /// `name` (`task_record`): its value starts it there (`emitTask`).
    task_slot: ?struct { call: Sexp, name: []const u8 } = null,
    /// Closure bodies being emitted around the current point. Each names
    /// its environment `__rig_self`, `__rig_self1`, ... so a closure
    /// inside another does not shadow the outer one's.
    closure_depth: u32 = 0,
    /// `raw` blocks around the current point. A `match` inside one keeps
    /// Zig's test that its enum holds a named tag (`rig.namedTag`).
    raw_depth: u32 = 0,
    /// The outermost `raw` block around the current point, whose exits a
    /// debug build checks (`openRaw`).
    raw_frame: ?RawFrame = null,
    /// The exit state of a `raw` block in value position, which the next
    /// `emitYieldBlock`, its body's, marks before it yields its value.
    raw_yield: []const u8 = "",
    nominal: ?Nominal = null,
    /// The module's additions (`add Int: Shape`), whose methods its
    /// witnesses hold (`emitWitnesses`).
    additions: std.ArrayList(Sexp) = .empty,
    /// The next expression sits in a delimited position (after `=`,
    /// between commas, inside parentheses) and needs no outer parentheses.
    bare: bool = false,
    /// The value being emitted is a write view: a pointer local in tail
    /// position yields the pointer, not the value behind it.
    ptr_tail: bool = false,
    /// What the context of the value being emitted does with it
    /// (`facts.Use`), and the value it was recorded for or a part of that
    /// value (`facts.syntax.valueParts`) the use reaches.
    use: ?facts.Use = null,
    use_node: Sexp = .nil,
    /// The value parts of each `match` that has been the value whose use
    /// is known, by the match (`partOfUse`), found once so that telling
    /// whether a value is one of them walks no arm.
    match_parts: std.AutoHashMapUnmanaged(PartKey, std.AutoHashMapUnmanaged(PartKey, void)) = .empty,
    /// Emitting an operand of arithmetic or an index: compile-time names
    /// (compile-time parameters, fixed locals of them) are read through `rig.rt` so Zig
    /// evaluates the operation at run time, as Rig checked it.
    rt_names: bool = false,
    /// Emitting a compile-time argument, which must stay compile-time known.
    keep_comptime: bool = false,
    /// A module constant's value is being written (`emitConst`). It is in
    /// no body the LIR lowers, so its lifts are read from the facts.
    in_const: bool = false,
    /// Emitting an operand of arithmetic in a float type or a type
    /// parameter: an integer literal is a value of that type, so `7 / 2`
    /// in a `Float` is `3.5`, and in a `T` divides as `T`'s instance does.
    literal_ty: ?TypeId = null,
    /// Emitting the object chain of an assignment target: an indexed
    /// element in it is a slot, not a copy.
    place_chain: bool = false,
    /// The node whose coercions are being written, and those made around
    /// the point being written, which its value is written inside
    /// (`emitValue`).
    coercing: struct { node: Sexp = .nil, made: std.EnumSet(Coerce) = .empty } = .{},
    /// The label of the call being written whose duration forms join
    /// its failure (`sema.DurationHow.folded`): a conversion that fails
    /// breaks out of it with the callee's error (`emitCallPlain`).
    fold_label: ?[]const u8 = null,
    /// Arguments and selves of the calls being emitted that were
    /// evaluated into temporaries first (`emitCallHeld`), innermost
    /// call last.
    hoisted: std.ArrayList(Hoisted) = .empty,
    /// The owning temporaries of the statements being emitted, each held
    /// in a slot its statement drops (`sema.dropsTemp`).
    temp_slots: std.ArrayList(TempSlot) = .empty,
    /// The slots of the copies the statements being emitted erase
    /// (`emitErasedSlots`).
    erased_slots: std.ArrayList(ErasedSlot) = .empty,
    /// The loops and labeled blocks around the current point that a jump
    /// can name, innermost last.
    targets: std.ArrayList(JumpTarget) = .empty,
    /// The place being emitted is only read: a List element on its path
    /// is reached through `constSlot`.
    read_place: bool = false,
    /// The `match` subject being emitted, which it reaches where it is
    /// (`lower.matchesInPlace`): a generic read view held on its path,
    /// by its name, a field, or an element, is the value it reaches in
    /// place, `rig.viewedPtr(T, &view).*`, never a copy (`onSubjectPath`).
    subject_path: Sexp = .nil,
    /// A name was qualified as `__rig_module.name` (`writeModuleName`).
    uses_module: bool = false,
    /// A `$name` of a type parameter needs the module's table of names
    /// (`emitNamesTable`).
    uses_names: bool = false,
    /// A symbol or the type `Symbol` is written, so the module imports
    /// the program's symbols as `__rig_sym` (`src/symbols.zig`).
    uses_symbols: bool = false,
    /// The module pads a slot that is no number to a width, which counts
    /// its characters by std's `char.zig` (`closeSpecSlot`): the package
    /// holds it (`chars_filename`).
    uses_chars: bool = false,
    /// The module declares an `extern "c"`, so the program links libc.
    links_libc: bool = false,
    /// Its `main` can fail, so an interrupt cancels it (`Config.interrupt`).
    interrupt: bool = false,
    /// Fill each hidden storage location with `0xAA` when its scope ends
    /// (`rig.poison`), so a view that outlives it reads garbage: set for
    /// the sanitizer (`RIG_SANITIZE`).
    poison: bool = false,
    /// A fault for the test of `checkOlderViews` (`RIG_SELF_CHECK_NEST=1`,
    /// which only a self-checking compiler reads): declare the younger
    /// name of each pair in a block of its own.
    nest_younger: bool = false,
    /// The Zig error set of every error of the module's error sets,
    /// which its fallible Zig-backed functions may return.
    module_errors: []const u8 = "error{}",
    /// The statement or declaration being emitted, where an internal
    /// error about a node without a position is reported.
    stmt: Sexp = .nil,
    /// Write every test, ignoring which are known to pass (`provenOf`):
    /// `RIG_NO_PROOFS`, for the differential run of the proofs.
    no_proofs: bool = false,
    /// The Zig name of each flag written (`emitFlag`), by the statement
    /// it is made before; a test proven while a flag holds is written so
    /// only once its flag is (`provenIf`).
    flag_names: std.AutoHashMapUnmanaged(facts.NodeKey, []const u8) = .empty,
    /// Hold every object's optional as a tagged struct, so the program
    /// compiles only if every operation on one goes through the optional
    /// helpers (`RIG_STRICT_OPTIONALS`, `Facts.optionalRouted`).
    strict_optionals: bool = false,
    /// The program makes tasks: its loops count their turns toward a
    /// yield check (`rig.turn`), and every cycle of its calls passes a
    /// check for work left waiting (`rig.tickCall`), so no task keeps
    /// the others waiting for long.
    yield_checks: bool = false,
    /// The program is built to be preempted by a signal
    /// (`Package.preempting` in main.zig), in place of its yield checks: every
    /// function it writes for the program's own code is placed in the
    /// section the runtime may stop a task in (`rig.preempt_section`).
    code_section: bool = false,
    /// While a `T!E`'s error set is written: the Zig set of its codes,
    /// never the `rig.ErrorValue` a value of it is.
    error_codes: bool = false,
    /// The call a `!` or `catch` is being written for, and the slot it
    /// gives that call, when the call may fail with fields: `emitArgs`
    /// passes it last.
    fail_slot: ?struct { call: Sexp, expr: []const u8 } = null,
    /// What the module imports the runtime by: its file in the package,
    /// or the module a batch shares (`runtime_module`).
    runtime_import: []const u8 = runtime_filename,
    /// The module's files, each by its path from the package root, which
    /// a `panic` names where it stands.
    file: diag.File = .{ .source = "", .path = "" },
    /// In a split build, what the module's emitted file is named, without
    /// `.zig`, which starts the symbol of each function it cuts.
    split_stem: []const u8 = "",
    /// The Zig name of each local of `SemContext.older_views` declared
    /// since the last function ended (`checkOlderViews`).
    older_names: std.AutoHashMapUnmanaged(SymbolId, []const u8) = .empty,
    /// The functions the module cuts, each exported by the unit that owns
    /// it (`emitCut`).
    cut_exports: std.ArrayList([]const u8) = .empty,
    /// Where each line of `source` starts, for the place of a failure's
    /// site (`markSite`), made at the first.
    line_starts: std.ArrayList(u32) = .empty,
    /// The line of `source` the last place was on (`placeAt`).
    last_line: usize = 0,
    /// Whether the Zig carries the marks `placeSites` reads its Rig
    /// places from: not for a release or a stripped build, which reads no
    /// trace's places.
    places: bool = true,
    /// The places the Zig being written stands in, innermost last
    /// (`enterLine`).
    line_marks: std.ArrayList(Place) = .empty,
    /// Whether the place `endLine` went back to is in the file and
    /// function of the one it left.
    left_outer: bool = false,

    pub fn init(allocator: std.mem.Allocator, source: []const u8, w: *Writer, ctx: Facts) Emitter {
        return .{
            .allocator = allocator,
            .source = source,
            .w = w,
            .arena = std.heap.ArenaAllocator.init(allocator),
            .facts = ctx,
        };
    }

    pub fn deinit(self: *Emitter) void {
        for (self.scopes.items) |*s| s.locals.deinit(self.allocator);
        self.scopes.deinit(self.allocator);
        self.local_by_sym.deinit(self.allocator);
        self.local_names.deinit(self.allocator);
        self.module_names.deinit(self.allocator);
        self.used_modules.deinit(self.allocator);
        self.tests.deinit(self.allocator);
        self.hoisted.deinit(self.allocator);
        self.temp_slots.deinit(self.allocator);
        self.erased_slots.deinit(self.allocator);
        self.additions.deinit(self.allocator);
        self.targets.deinit(self.allocator);
        self.cut_exports.deinit(self.allocator);
        self.older_names.deinit(self.allocator);
        self.flag_names.deinit(self.allocator);
        self.line_starts.deinit(self.allocator);
        self.line_marks.deinit(self.allocator);
        if (self.lowered) |*l| l.deinit();
        self.arena.deinit();
    }

    pub fn emit(self: *Emitter, sexp: Sexp) Error!void {
        try self.w.writeAll("const std = @import(\"std\");\n");
        try self.w.print("const rig = @import(\"{s}\");\n", .{self.runtime_import});
        if (!sexp.isKind(.module)) return;
        self.lowered = try self.facts.lower(self.allocator, sexp, self.strict_optionals);
        for (self.lowered.?.owners) |o| if (o.skip) |why| if (!o.ct) return self.unsupported(why.node, "a body lowering does not cover");
        const decls = ir.Module.decls(sexp);
        try self.collectModule(decls);
        for (decls) |d0| {
            const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
            if (!d.isKind(.errors)) continue;
            const set = try self.fmt("{f}", .{ident(self.srcText(ir.Errors.name(d)))});
            self.module_errors = if (std.mem.eql(u8, self.module_errors, "error{}")) set else try self.fmt("{s} || {s}", .{ self.module_errors, set });
        }
        for (decls) |decl| {
            // A compile-time function runs in the checker; its calls are
            // the values it computed. An addition's methods are written in
            // its witnesses (`emitWitnesses`).
            if (rig.isCtFun(decl)) continue;
            if (rig.unpub(decl).isKind(.api_add)) {
                try self.additions.append(self.allocator, rig.unpub(decl));
                continue;
            }
            try self.w.writeAll("\n");
            try self.emitDecl(decl);
        }
        try self.emitWitnesses();
        try self.emitCtHidden();
        try self.emitTestTable();
        try self.emitAsked();
        if (self.uses_module) try self.w.writeAll("\nconst __rig_module = @This();\n");
        if (self.uses_names) try self.emitNamesTable();
        for ([_]SymbolId{ self.facts.builtins.endian.sym, self.facts.builtins.arch.sym, self.facts.builtins.os.sym, self.facts.builtins.feature.sym, self.facts.builtins.order.sym }) |sym| if (self.facts.hasTextTable(sym)) try self.emitTextTable(sym);
        if (self.uses_symbols) try self.w.print("\nconst __rig_sym = @import(\"{s}\");\n", .{symbols_filename});
        if (self.uses_chars) try self.w.print("\nconst __rig_chars = @import(\"{s}\");\n", .{chars_filename});
        if (self.cut_exports.items.len > 0) {
            try self.w.writeAll("\ncomptime {\n    if (" ++ rt(.split) ++ ".on) {\n        @setEvalBranchQuota(" ++ rt(.eval_quota) ++ ");\n");
            for (self.cut_exports.items) |e| try self.w.print("        {s}\n", .{e});
            try self.w.writeAll("    }\n}\n");
        }
    }

    // =========================================================================
    // Module-level declarations
    // =========================================================================

    fn collectModule(self: *Emitter, decls: []const Sexp) Error!void {
        const a = self.allocator;
        try self.module_names.put(a, "std", {});
        try self.module_names.put(a, "rig", {});
        for (decls) |d0| {
            if (d0.isKind(.zig_extern)) try self.collectModule(ir.ZigExtern.decls(d0));
            const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
            const kind = d.kind() orelse continue;
            const name = if (kind == .set) ir.Set.target(d) else if (ir.has(kind, .name)) ir.get(d, .name) else continue;
            if (name != .src) continue;
            try self.module_names.put(a, try self.fmt("{f}", .{ident(self.srcText(name))}), {});
        }
    }

    fn emitDecl(self: *Emitter, sexp: Sexp) Error!void {
        self.stmt = sexp;
        switch (sexp.kind().?) {
            // Every declaration is emitted `pub`, so `pub` adds nothing.
            .@"pub" => try self.emitDecl(ir.Pub.decl(sexp)),
            .fun, .sub => try self.emitFun(sexp),
            .extern_fun, .extern_sub => try self.emitExtern(ir.get(sexp, .name)),
            .zig_extern => try self.emitZigExtern(sexp),
            .@"extern" => try self.emitExtern(ir.Extern.name(sexp)),
            .use => try self.emitUse(sexp),
            .@"struct" => try self.emitStruct(sexp),
            .@"enum" => try self.emitEnum(sexp),
            .errors => try self.emitErrorSet(sexp),
            .error_join => try self.emitErrorJoin(sexp),
            .generic_struct => try self.emitGenericStruct(sexp),
            .generic_enum => try self.emitGenericEnum(sexp),
            .api => try self.emitApi(sexp),
            .type => try self.emitTypeAlias(sexp),
            .@"test" => try self.emitTest(sexp),
            .set => try self.emitConst(sexp),
            else => return self.unsupported(sexp, "this top-level form"),
        }
    }

    /// The hidden constants of the module's compile-time array values, each
    /// written once, however many calls read it (`cteval.recordCall`).
    fn emitCtHidden(self: *Emitter) Error!void {
        for (self.facts.ctHidden(), 0..) |h, i| {
            try self.w.print("\nconst __rig_ct_{d}: ", .{i});
            try self.emitTypeTy(h.ty);
            try self.w.writeAll(" = ");
            try self.writeCtValue(h.value, h.ty);
            try self.w.writeAll(";\n");
        }
    }

    /// A compile-time call's value: the hidden constant that holds an
    /// array, or the value written out.
    fn emitCtCall(self: *Emitter, r: facts.CtResult) Error!void {
        if (r.hidden) |i| return self.w.print("__rig_ct_{d}", .{i});
        try self.writeCtValue(r.value, r.ty);
    }

    /// Value `v` of type `ty` as a Zig literal: `@as(i64, 7)`, `true`,
    /// `@as(Mode, .loose)`, `[_]i64{ 0, 1, 4 }`.
    fn writeCtValue(self: *Emitter, v: facts.CtVal, ty: TypeId) Error!void {
        switch (v) {
            .int => |i| {
                try self.writeAsOpen(ty);
                try self.w.print("{d})", .{i});
            },
            .boolean => |b| try self.w.writeAll(if (b) "true" else "false"),
            .variant => |i| {
                try self.writeAsOpen(ty);
                try self.w.print(".{f})", .{ident(self.facts.variantName(ty, i))});
            },
            .array => |arr| {
                const elem = self.facts.types.get(ty).array.elem;
                try self.w.writeAll("[_]");
                try self.emitTypeTy(elem);
                try self.w.writeAll("{ ");
                for (0..arr.len()) |k| {
                    if (k > 0) try self.w.writeAll(", ");
                    const e = arr.at(k);
                    switch (e) {
                        .int => |n| try self.w.print("{d}", .{n}),
                        .boolean => |b| try self.w.writeAll(if (b) "true" else "false"),
                        .variant => |n| try self.w.print(".{f}", .{ident(self.facts.variantName(elem, n))}),
                        .array => try self.writeCtValue(e, elem),
                    }
                }
                try self.w.writeAll(" }");
            },
        }
    }

    /// A module-level constant, `name = value`. A vector is a Zig `var`,
    /// never written: Zig knows no vector when it compiles
    /// (`writeVectorOpen`), and LLVM still folds the never-written value.
    /// Its value is also the constant `__rig_init_<name>`, which a field's
    /// default reads (`emitDefault`), since Zig must know a default when
    /// it compiles. A `none` of an optional held in its payload's bytes
    /// (`Opt(Node)` of an object that names its none) is built by the
    /// runtime's helper, which Zig runs as it compiles:
    /// `rig.pack(rig.Opt(Node), null)`.
    fn emitConst(self: *Emitter, node: Sexp) Error!void {
        const target = ir.Set.target(node);
        const ty = self.typeOf(target) orelse return self.unsupported(node, "an untyped constant");
        const vector = self.facts.types.get(ty) == .simd;
        const name = self.srcText(target);
        if (vector) try self.w.print("pub const __rig_init_{s}: ", .{name}) else try self.w.print("pub const {f}: ", .{ident(name)});
        try self.emitTypeTy(ty);
        try self.w.writeAll(" = ");
        {
            const saved = self.keep_comptime;
            defer self.keep_comptime = saved;
            self.keep_comptime = true;
            self.in_const = true;
            defer self.in_const = false;
            try self.emitBare(ir.Set.value(node));
        }
        try self.w.writeAll(";\n");
        if (!vector) return;
        try self.w.print("pub var {f}: ", .{ident(name)});
        try self.emitTypeTy(ty);
        try self.w.print(" = __rig_init_{s};\n", .{name});
    }

    /// A `use` imports the module's emitted file under a name of the
    /// emitter's (`writeModuleZig`), whatever name the `use` binds: a
    /// `use` binds its name in its own file only, and a local of any
    /// file may have it.
    fn emitUse(self: *Emitter, node: Sexp) Error!void {
        const path = ir.Use.name(node);
        const alias = ir.Use.alias(node);
        const name = if (alias != .nil) alias else if (path.isKind(.member)) ir.Member.name(path) else path;
        const sym = self.facts.node(.symbolOf, name) orelse return self.unsupported(node, "an unresolved `use`");
        const module = self.facts.moduleOf(sym) orelse return self.unsupported(node, "an unresolved `use`");
        if ((try self.used_modules.getOrPut(self.allocator, module)).found_existing) return;
        const foreign = self.facts.foreign(module) orelse return self.unsupported(node, "an unloaded module");
        try self.w.writeAll("const ");
        try self.writeModuleZig(module);
        try self.w.print(" = @import(\"{s}\");\n", .{foreign.zig_file});
    }

    /// The Zig name of an imported module: `__rig_m<id>_<name>`.
    fn writeModuleZig(self: *Emitter, module: u32) Error!void {
        const name = if (self.facts.foreign(module)) |f| f.name else "";
        try self.w.print("__rig_m{d}_", .{module});
        for (name) |c| try self.w.writeByte(if (c == '.') '_' else c);
    }

    /// `extern_fun` / `extern_sub`, a C function, or `extern`, a C
    /// variable.
    fn emitExtern(self: *Emitter, name_node: Sexp) Error!void {
        self.links_libc = true;
        const ty = try self.declType(name_node);
        const f = self.facts.layout(.fnType, ty) orelse {
            try self.w.print("extern \"c\" var {f}: ", .{ident(self.srcText(name_node))});
            try self.emitTypeTy(ty);
            return self.w.writeAll(";\n");
        };
        try self.w.print("extern \"c\" fn {f}(", .{ident(self.srcText(name_node))});
        try self.emitTypeList(f.params);
        try self.w.writeAll(") ");
        try self.emitTypeTy(f.returns);
        try self.w.writeAll(";\n");
    }

    /// `extern zig "file.zig"`: each declaration is the function of the
    /// same name in the standard library's Zig file, written beside the
    /// runtime as `rig/std/file.zig`, and a compile-time check that its
    /// Zig type is exactly the one the Rig signature lowers to. A
    /// fallible one's Zig function returns a narrower error set, only of
    /// the module's errors (`rig.expectShim`), so the declaration is a
    /// function of the Rig type that calls it.
    fn emitZigExtern(self: *Emitter, node: Sexp) Error!void {
        const file = self.srcText(ir.ZigExtern.file(node));
        const shim = try self.fmt("__rig_shim_{d}", .{self.nextId()});
        try self.w.print("const {s} = @import(\"rig/std/{s}\");\n", .{ shim, file[1 .. file.len - 1] });
        for (ir.ZigExtern.decls(node)) |d0| {
            const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
            const name = ir.get(d, .name);
            // A constant: Zig's value, coerced to the type Rig declares,
            // so Zig compiles a branch on it as a compile-time choice.
            if (d.isKind(.zig_const)) {
                try self.w.print("pub const {f}: ", .{ident(self.srcText(name))});
                try self.emitTypeTy(try self.declType(name));
                try self.w.print(" = {s}.{f};\n", .{ shim, exactIdent(self.srcText(name)) });
                continue;
            }
            const f = self.facts.layout(.fnType, try self.declType(name)) orelse return self.unsupported(name, "an untyped function");
            // Type parameters: a function of them that calls the Zig
            // one with them first, which Zig checks at each instance.
            const tparams = facts.syntax.tparamsOf(d).items();
            if (tparams.len > 0) {
                try self.w.print("pub inline fn {f}(", .{ident(self.srcText(name))});
                for (tparams, 0..) |tp, i| try self.w.print("{s}comptime {f}: type", .{ if (i > 0) ", " else "", ident(self.srcText(tp)) });
                for (f.params, 0..) |p, i| {
                    try self.w.print(", __rig_a{d}: ", .{i});
                    try self.emitTypeTy(p);
                }
                try self.w.writeAll(") ");
                if (f.returns == self.facts.types.void_id) try self.w.writeAll("void") else try self.emitTypeTy(f.returns);
                try self.w.print(" {{\n    return {s}.{f}(", .{ shim, exactIdent(self.srcText(name)) });
                for (tparams, 0..) |tp, i| try self.w.print("{s}{f}", .{ if (i > 0) ", " else "", ident(self.srcText(tp)) });
                for (0..f.params.len) |i| try self.w.print(", __rig_a{d}", .{i});
                try self.w.writeAll(");\n}\n");
                continue;
            }
            if (self.facts.types.get(f.returns) == .fallible) {
                try self.w.print("pub fn {f}(", .{ident(self.srcText(name))});
                for (f.params, 0..) |p, i| {
                    if (i > 0) try self.w.writeAll(", ");
                    try self.w.print("__rig_a{d}: ", .{i});
                    try self.emitTypeTy(p);
                }
                // Zig fails with codes alone, but takes the slot a
                // function that may fail with fields is called with.
                const out = self.failsWithFields(f.returns);
                if (out) try self.w.writeAll(if (f.params.len > 0) ", __out: " ++ rt(.ErrSlot) else "__out: " ++ rt(.ErrSlot));
                try self.w.writeAll(") ");
                try self.emitTypeTy(f.returns);
                try self.w.writeAll(" {\n");
                if (out) {
                    // A Zig function that takes the slot last fills it
                    // (`rig.failText`).
                    try self.w.print("    if (comptime " ++ rt(.shimTakesSlot) ++ "({s}.{f}, {d})) return {s}.{f}(", .{ shim, exactIdent(self.srcText(name)), f.params.len, shim, exactIdent(self.srcText(name)) });
                    for (0..f.params.len) |i| try self.w.print("__rig_a{d}, ", .{i});
                    try self.w.writeAll("__out);\n");
                }
                try self.w.print("    return {s}.{f}(", .{ shim, exactIdent(self.srcText(name)) });
                for (0..f.params.len) |i| try self.w.print("{s}__rig_a{d}", .{ if (i > 0) ", " else "", i });
                try self.w.writeAll(");\n}\n");
            } else {
                try self.w.print("pub const {f} = {s}.{f};\n", .{ ident(self.srcText(name)), shim, exactIdent(self.srcText(name)) });
            }
            try self.w.print("comptime {{\n    " ++ rt(.expectShim) ++ "({s}.{f}, fn (", .{ shim, exactIdent(self.srcText(name)) });
            try self.emitTypeList(f.params);
            try self.w.writeAll(") ");
            if (f.returns == self.facts.types.void_id) try self.w.writeAll(if (self.facts.declaredNever(name)) "noreturn" else "void") else try self.emitTypeTy(f.returns);
            try self.w.print(", {s}, \"{s}.{s}\");\n}}\n", .{ self.module_errors, self.facts.name, self.srcText(name) });
        }
    }

    fn emitTypeAlias(self: *Emitter, node: Sexp) Error!void {
        const name = ir.Type.name(node);
        const ty = try self.declType(name);
        // An alias of a bare API object's type names it for `$name`
        // alone.
        if (self.facts.objectBare(ty)) return;
        try self.w.print("pub const {f} = ", .{ident(self.srcText(name))});
        try self.emitTypeTy(ty);
        try self.w.writeAll(";\n");
    }

    /// The type sema gave the declaration named by `name_node`.
    fn declType(self: *Emitter, name_node: Sexp) Error!TypeId {
        const sym = self.facts.node(.symbolOf, name_node) orelse return self.unsupported(name_node, "an unresolved declaration");
        return self.symType(sym) orelse self.unsupported(name_node, "an untyped declaration");
    }

    /// `(test "name" body)` → a function listed in the module's
    /// `__rig_tests` table, which `rig test` runs (`rig.runTests`). Only
    /// the root module's tests are emitted; an imported module's are
    /// checked and left out.
    fn emitTest(self: *Emitter, node: Sexp) Error!void {
        if (!self.facts.is_root) return;
        try self.expectWalked(node);
        const func = try self.fmt("__rig_test_{d}", .{self.tests.items.len});
        try self.tests.append(self.allocator, .{ .name = self.srcText(ir.Test.name(node)), .func = func });
        // A test that may fail with fields is given the slot they go in,
        // which `rig.runTests` shows and drops.
        try self.w.print("fn {s}(__out: " ++ rt(.ErrSlot) ++ ") anyerror!void ", .{func});
        // A trace names it on one line.
        const shown = try self.arena.allocator().dupe(u8, self.srcText(ir.Test.name(node)));
        std.mem.replaceScalar(u8, shown, '\n', ' ');
        self.fun = .{ .name = try self.fmt("test {s}", .{shown}), .has_out = true, .out_unmarked = true };
        try self.enterLine(node);
        try self.emitBlock(ir.Test.body(node));
        try self.leaveLine();
        try self.w.writeAll("\n");
    }

    /// A test's last line, or a `return` in a test, that gives the
    /// `Bool` deciding it: `false` hands `rig.testFalse` the report, and
    /// a `return` then ends the test.
    fn emitTestCheck(self: *Emitter, stmt: Sexp, report: []const u8) Error!void {
        const returns = stmt.isKind(.@"return");
        if (returns) try self.w.writeAll("{ ");
        try self.w.writeAll("if (!(");
        try self.emitBare(if (returns) ir.Return.value(stmt) else stmt);
        try self.w.print(")) " ++ rt(.testFalse) ++ "(\"{f}\");", .{std.zig.fmtString(report)});
        if (returns) try self.w.writeAll(" return; }");
    }

    fn emitTestTable(self: *Emitter) Error!void {
        if (self.tests.items.len == 0) return;
        try self.w.writeAll("\npub const __rig_tests = [_]" ++ rt(.Test) ++ "{\n");
        for (self.tests.items) |t| {
            try self.w.writeAll("    .{ .name = ");
            try self.w.writeAll(try facts.syntax.zigLiteral(self.arena.allocator(), t.name));
            try self.w.print(", .func = {s} }},\n", .{t.func});
        }
        try self.w.writeAll("};\n");
    }

    // -------------------------------------------------------------------------
    // Nominal types
    // -------------------------------------------------------------------------

    /// `(struct Name (: field type)... methods...)`.
    fn emitStruct(self: *Emitter, node: Sexp) Error!void {
        const name = self.srcText(ir.Struct.name(node));
        const members = ir.Struct.members(node);
        const prev = try self.enterNominal(ir.Struct.name(node), false, members);
        defer self.nominal = prev;
        // A word-held object is one word (`program.decideWords`); a
        // word-sized one says so, for the runtime's `ReadView`.
        const sym = self.nominal.?.sym;
        if (self.facts.wordHeldBitsOfSym(sym)) |bits| {
            self.nominal.?.word = true;
            try self.w.print("pub const {f} = packed struct(u{d}) {{\n", .{ ident(name), bits });
        } else if (self.facts.isExact(sym)) {
            // `exact`: its fields in declaration order, its bytes theirs.
            try self.w.print("pub const {f} = extern struct {{\n", .{ident(name)});
        } else try self.w.print("pub const {f} = struct {{\n", .{ident(name)});
        if (self.facts.layout(.cellObjectSym, sym)) try self.w.writeAll("    pub const " ++ runtime_names.decl(.synced) ++ " = {};\n");
        try self.emitFields(1);
        try self.emitRigName(1);
        try self.emitOwnApis(1);
        try self.emitStrictOptional(1);
        try self.emitNamedNone(1);
        try self.emitMethods(members, 1);
        try self.w.writeAll("};\n");
    }

    /// An object that names its none (`none id == 0`): the field and the
    /// value its optional holds for `none` (`rig.Opt`, `rig.notNone`).
    fn emitNamedNone(self: *Emitter, depth: u32) Error!void {
        const sym = self.nominal.?.sym;
        const none = self.facts.namedNoneOfSym(sym) orelse return;
        const field = for (self.facts.symbols.items[sym].fields orelse &.{}) |f| {
            if (std.mem.eql(u8, f.name, none.field)) break f;
        } else return self.unsupported(.nil, "an object's none without its field");
        try self.writeIndent(depth);
        try self.w.print("pub const " ++ runtime_names.decl(.none_field) ++ " = \"{f}\";\n", .{std.zig.fmtString(none.field)});
        try self.writeIndent(depth);
        try self.w.writeAll("pub const __rig_none: ");
        try self.emitTypeTy(field.ty);
        if (none.variant) |v| try self.w.print(" = .{f};\n", .{ident(v)}) else try self.w.print(" = {d};\n", .{none.value});
        // Its optional is the size of the object itself.
        try self.writeIndent(depth);
        try self.w.writeAll("comptime {\n");
        try self.writeIndent(depth + 1);
        try self.w.writeAll("if (@sizeOf(" ++ rt(.Opt) ++ "(@This())) != @sizeOf(@This())) @compileError(\"rig: an object's optional is larger than the object, though it names its none\");\n");
        try self.writeIndent(depth);
        try self.w.writeAll("}\n");
    }

    /// Under `RIG_STRICT_OPTIONALS`, the object or payload enum being
    /// emitted asks for its optional to be held as a tagged struct
    /// (`rig.Opt`).
    fn emitStrictOptional(self: *Emitter, depth: u32) Error!void {
        if (!self.strict_optionals or !self.facts.layout(.isCompoundSym, self.nominal.?.sym)) return;
        try self.writeIndent(depth);
        try self.w.writeAll("pub const " ++ runtime_names.decl(.strict_optional) ++ " = {};\n");
    }

    /// `(generic_struct Name (T...) members...)` → a type-returning function.
    fn emitGenericStruct(self: *Emitter, node: Sexp) Error!void {
        const members = ir.GenericStruct.members(node);
        const prev = try self.enterNominal(ir.GenericStruct.name(node), true, members);
        defer self.nominal = prev;
        try self.emitGenericHead(ir.GenericStruct.tparams(node), "struct");
        if (self.facts.layout(.cellObjectSym, self.nominal.?.sym)) try self.w.writeAll("        pub const " ++ runtime_names.decl(.synced) ++ " = {};\n");
        try self.emitFields(2);
        try self.emitRigName(2);
        try self.emitOwnApis(2);
        try self.emitStrictOptional(2);
        try self.emitMethods(members, 2);
        try self.w.writeAll("    };\n}\n");
    }

    /// `(enum Name variants... methods...)`: a Zig enum, an enum with
    /// explicit values, or a tagged union when any variant has a payload.
    fn emitEnum(self: *Emitter, node: Sexp) Error!void {
        const name = self.srcText(ir.Enum.name(node));
        const members = ir.Enum.members(node);
        const prev = try self.enterNominal(ir.Enum.name(node), false, members);
        defer self.nominal = prev;

        // How the enum is held (`sema.enumHeld`), which the checker counts
        // words by too; `sema.enumBytes` reads the same for its size.
        const has_values = self.facts.symbols.items[self.nominal.?.sym].flags.enum_valued;
        if (self.facts.layout(.enumHeld, self.nominal.?.sym) == .tagged_union) {
            try self.w.print("pub const {f} = union(enum) {{\n", .{ident(name)});
            try self.emitUnionVariants(1);
        } else {
            // An enum an `exact` object holds names its tag type, which a
            // Zig `extern struct` needs.
            if (has_values) {
                try self.w.print("pub const {f} = enum(u32) {{\n", .{ident(name)});
            } else if (self.facts.exactEnumBytes(self.nominal.?.sym)) |bytes| {
                try self.w.print("pub const {f} = enum(u{d}) {{\n", .{ ident(name), 8 * @as(u32, bytes) });
            } else try self.w.print("pub const {f} = enum {{\n", .{ident(name)});
            for (self.nominalFields()) |f| {
                if (!f.is_variant) continue;
                try self.w.print("    {f}", .{ident(f.name)});
                if (has_values) try self.w.print(" = {d}", .{f.value.?});
                try self.w.writeAll(",\n");
            }
            if (self.facts.hasTextTable(self.nominal.?.sym)) try self.emitTextTable(self.nominal.?.sym);
        }
        try self.emitRigName(1);
        try self.emitOwnApis(1);
        try self.emitStrictOptional(1);
        try self.emitMethods(members, 1);
        try self.w.writeAll("};\n");
    }

    /// `__rig_text: rig.NameTable = ...;`: the table of plain enum
    /// `sym`'s names, in declaration order, which `E.from_text(word)`
    /// looks `word` up in (`rig.enumFromText`). A declared enum holds it
    /// as `E.__rig_text`; a module that looks up a built-in enum's names
    /// holds the table itself, as `__rig_text_Endian` or `__rig_text_Os`.
    fn emitTextTable(self: *Emitter, sym: SymbolId) Error!void {
        const a = self.arena.allocator();
        var names: std.ArrayList([]const u8) = .empty;
        for (self.facts.symbols.items[sym].fields orelse &.{}) |f| if (f.is_variant) try names.append(a, f.name);
        if (self.facts.isBuiltinEnum(sym)) {
            try self.w.print("\nconst __rig_text_{s}: " ++ rt(.NameTable) ++ " = ", .{self.facts.symbols.items[sym].name});
        } else try self.w.writeAll("    pub const __rig_text: " ++ rt(.NameTable) ++ " = ");
        try nametable.write(self.w, names.items, try nametable.build(a, names.items));
        try self.w.writeAll(";\n");
    }

    /// The table of plain enum `ty`'s names (`emitTextTable`).
    fn writeTextTable(self: *Emitter, ty: TypeId) Error!void {
        const decl = self.facts.nominalDecl(ty) orelse return self.unsupported(.nil, "the names of a type that is no enum");
        if (decl.facts.isBuiltinEnum(decl.sym)) return self.w.print("__rig_text_{s}", .{decl.symbol().name});
        try self.emitTypeTy(ty);
        try self.w.writeAll(".__rig_text");
    }

    /// `(generic_enum Name (T...) variants... methods...)`.
    fn emitGenericEnum(self: *Emitter, node: Sexp) Error!void {
        const members = ir.GenericEnum.members(node);
        const prev = try self.enterNominal(ir.GenericEnum.name(node), true, members);
        defer self.nominal = prev;
        if (self.facts.layout(.enumHeld, self.nominal.?.sym) != .tagged_union) return self.unsupported(node, "a generic enum held as no union");
        try self.emitGenericHead(ir.GenericEnum.tparams(node), "union(enum)");
        try self.emitUnionVariants(2);
        try self.emitRigName(2);
        try self.emitOwnApis(2);
        try self.emitStrictOptional(2);
        try self.emitMethods(members, 2);
        try self.w.writeAll("    };\n}\n");
    }

    /// `(errors Name v...)` → a Zig error set of its members' Zig names
    /// (`writeErrorName`).
    fn emitErrorSet(self: *Emitter, node: Sexp) Error!void {
        const set = self.srcText(ir.Errors.name(node));
        try self.w.print("pub const {f} = error{{\n", .{ident(set)});
        for (ir.Errors.members(node)) |v| {
            const name = if (v == .src) v else if (v.isKind(.variant)) ir.Variant.name(v) else continue;
            try self.w.writeAll("    ");
            try writeErrorName(self.w, self.facts, set, self.srcText(name));
            try self.w.writeAll(",\n");
        }
        try self.w.writeAll("};\n");
        // Each member with fields: the struct of them, which its value's
        // data holds (`rig.ErrorValue`).
        const sym = self.facts.node(.symbolOf, ir.Errors.name(node)) orelse return;
        for (self.facts.symbols.items[sym].fields orelse &.{}) |f| {
            const payload = f.payload orelse continue;
            if (!f.is_variant or payload.len == 0) continue;
            try self.w.print("pub const {f} = struct {{\n", .{ident(try self.fmt("{s}__{s}", .{ set, f.name }))});
            for (payload) |p| {
                try self.w.print("    {f}: ", .{ident(p.name)});
                try self.emitTypeTy(p.ty);
                if (p.default) |d| {
                    try self.w.writeAll(" = ");
                    try self.emitDefault(self.facts, d, p.ty, true);
                }
                try self.w.writeAll(",\n");
            }
            try self.w.writeAll("};\n");
        }
    }

    /// Whether a value of `ty` is a `rig.ErrorValue`: `error`, or of a set
    /// with a member with fields, or a union of one. (With no field in
    /// the program, an `ErrorValue` is its code.)
    fn isErrorValueTy(self: *Emitter, ty: TypeId) bool {
        return self.facts.layout(.isErrorValueForm, ty);
    }

    /// The struct of the fields of member `member` of error set `set`, as
    /// this module names it.
    fn emitMemberFieldsTy(self: *Emitter, set: TypeId, member: []const u8) Error!void {
        const decl = self.facts.nominalDecl(set) orelse return self.unsupported(.nil, "an error of no set");
        const name = try self.fmt("{s}__{s}", .{ decl.symbol().name, member });
        if (decl.module_id) |m| {
            try self.writeModuleRef(m);
            return self.w.print(".{f}", .{ident(name)});
        }
        try self.w.print("{f}", .{ident(name)});
    }

    /// `error L = A | B`: the Zig sets merged, `A || B`.
    fn emitErrorJoin(self: *Emitter, node: Sexp) Error!void {
        const sym = self.facts.node(.symbolOf, ir.ErrorJoin.name(node)) orelse return self.unsupported(node, "an unresolved union of error sets");
        try self.w.print("pub const {f} = ", .{ident(self.srcText(ir.ErrorJoin.name(node)))});
        const parts = self.facts.symbols.items[sym].error_parts orelse &.{};
        // Each part is its set of codes, whether or not a member has fields.
        const saved = self.error_codes;
        defer self.error_codes = saved;
        self.error_codes = true;
        if (parts.len == 0) try self.w.writeAll("error{}");
        for (parts, 0..) |part, i| {
            if (i > 0) try self.w.writeAll(" || ");
            try self.emitTypeTy(part);
        }
        try self.w.writeAll(";\n");
    }

    /// Member `name` of error set `set` as a Zig error value.
    fn writeError(self: *Emitter, set: TypeId, name: []const u8, at: Sexp) Error!void {
        const decl = self.facts.nominalDecl(set) orelse return self.unsupported(at, "an error of no error set");
        try self.w.writeAll("error.");
        try writeErrorName(self.w, decl.facts, decl.symbol().name, name);
    }

    /// A member without fields, `E.name`, as a value: the Zig error where
    /// the function fails with it or its type is a set of codes, else a
    /// `rig.ErrorValue` holding no fields.
    fn writeErrorMemberValue(self: *Emitter, set: TypeId, name: []const u8, at: Sexp) Error!void {
        const failing = self.fun.has_out and self.facts.node(.isFailingLeaf, at);
        if (failing or self.error_codes or !self.isErrorValueTy(set)) return self.writeError(set, name, at);
        try self.w.writeAll(rt(.ErrorValue) ++ ".of(");
        try self.writeError(set, name, at);
        try self.w.writeAll(", .{})");
    }

    /// Whether `sexp` is an error, or an optional of one, that may carry
    /// fields, a `rig.ErrorValue`.
    fn holdsErrorValueOpt(self: *Emitter, sexp: Sexp) bool {
        const ty = self.typeOf(sexp) orelse return false;
        return self.isErrorValueTy(self.unwrapOptionals(self.peelViews(ty)));
    }

    fn enterNominal(self: *Emitter, name_node: Sexp, generic: bool, members: []const Sexp) Error!?Nominal {
        const prev = self.nominal;
        const sym = self.facts.node(.symbolOf, name_node) orelse return self.unsupported(name_node, "an unresolved type");
        const name = if (generic) "__rig_Self" else try self.fmt("{f}", .{ident(self.srcText(name_node))});
        self.nominal = try self.nominalOf(name, sym, members);
        self.nominal.?.rig_name = self.srcText(name_node);
        return prev;
    }

    fn nominalOf(self: *Emitter, name: []const u8, sym: SymbolId, members: []const Sexp) Error!Nominal {
        const a = self.arena.allocator();
        var n: Nominal = .{ .name = name, .sym = sym, .rig_methods = .empty, .zig_methods = .empty };
        for (members) |m| if (m.isKind(.fun) or m.isKind(.sub)) {
            const rig_name = self.srcText(ir.get(m, .name));
            try n.rig_methods.put(a, rig_name, {});
            try n.zig_methods.put(a, try self.fmt("{f}", .{ident(rig_name)}), {});
        };
        return n;
    }

    /// `pub fn Name(comptime T: type, comptime n: i64, ...) type { return
    /// <container> {`. Its name (`emitRigName`) names every parameter.
    fn emitGenericHead(self: *Emitter, params: Sexp, container: []const u8) Error!void {
        try self.w.print("pub fn {f}(", .{ident(self.facts.symbols.items[self.nominal.?.sym].name)});
        for (params.items(), 0..) |p, i| {
            if (i > 0) try self.w.writeAll(", ");
            try self.w.print("comptime {f}: ", .{ident(facts.syntax.paramName(self.source, p).?)});
            if (p == .src) {
                try self.w.writeAll("type");
                if (self.facts.node(.symbolOf, p)) |sym| try self.writeWitnessParams(sym);
            } else try self.emitTypeTy(try self.declType(ir.get(p, .name)));
        }
        try self.w.writeAll(") type {\n");
        for (params.items()) |p| if (p == .src) if (self.facts.node(.symbolOf, p)) |sym| try self.discardWitnesses(sym, 1);
        try self.w.print("    return {s} {{\n        const __rig_Self = @This();\n\n", .{container});
    }

    // -------------------------------------------------------------------------
    // APIs of a program's own: witnesses (docs/design/apis.md, Stage 3)
    // -------------------------------------------------------------------------

    /// `api Shape`: its defaults, each a method generic over `Self`, the
    /// type that provides the API, and that type's witness, through which
    /// the body calls the API's methods: `pub fn __rig_defaults_Shape(comptime
    /// Self: type, comptime W_Self_Shape: type) type`. A witness names each
    /// default it takes (`emitWitness`). An API without defaults writes
    /// nothing.
    fn emitApi(self: *Emitter, node: Sexp) Error!void {
        const name_node = ir.Api.name(node);
        const id = self.facts.node(.symbolOf, name_node) orelse return self.unsupported(name_node, "an unresolved API");
        const sym = self.facts.symbols.items[id];
        try self.emitApiTable(id, sym);
        var defaults: std.ArrayList(Sexp) = .empty;
        for (ir.rest(node, .members)) |m| {
            if ((m.isKind(.fun) or m.isKind(.sub)) and ir.get(m, .body) != .nil) try defaults.append(self.arena.allocator(), m);
        }
        if (defaults.items.len == 0) return;
        const self_param = (sym.type_params orelse return self.unsupported(name_node, "an API without its `Self`"))[0];
        const prev = try self.enterNominal(name_node, false, defaults.items);
        defer self.nominal = prev;
        try self.w.print("pub fn __rig_defaults_{s}(comptime Self: type", .{sym.name});
        try self.writeWitnessParams(self_param);
        try self.w.writeAll(") type {\n");
        try self.discardWitnesses(self_param, 1);
        try self.w.writeAll("    return struct {\n");
        try self.emitMethods(defaults.items, 2);
        try self.w.writeAll("    };\n}\n");
    }

    /// `api Shape`'s table (docs/design/apis.md, Stage 4): a struct of a
    /// function pointer per method a call through an object reaches
    /// (`sema.TableEntry`), `pub const __rig_table_Shape = struct`, and
    /// the function that gives the table of type `T` and its witness `W`,
    /// `__rig_table_Shape_of(T, W, holding)`, whose entries each call the
    /// witness's method on the value the object holds, self given as the
    /// method takes it, and whose drop, clone, and weak entries are the
    /// holding's (`rig.ApiHolding`). Zig makes one table per API, type,
    /// and holding, and only where a conversion names it. Every name it
    /// declares is hidden (`__rig_T`, `__rig_W`, `__rig_H`,
    /// `__rig_entry_area`), so none shadows or meets a declaration of the
    /// module's own (`fun area`, `type T`), and every entry it holds
    /// beside the API's methods is `__rig_` and a word, which no method
    /// is named.
    fn emitApiTable(self: *Emitter, id: SymbolId, sym: facts.Symbol) Error!void {
        const entries = self.facts.objectTable(id);
        try self.w.print("pub const __rig_table_{s} = struct {{\n", .{sym.name});
        for (entries) |e| {
            if (!tableHolds(e)) continue;
            try self.w.print("    {f}: *const fn (", .{ident(e.member)});
            try self.writeEntrySignature(e, false);
            try self.w.writeAll(",\n");
        }
        // How the value prints, read only where the braces or the API
        // name `Print`; how a box of it is dropped, and cloned where the
        // braces name `Clone`, or a count of it given back and added; and
        // the weak count of a `*{A}`, made, given back, and upgraded.
        try self.w.writeAll("    __rig_print: " ++ rt(.ErasedPrint) ++ ",\n");
        try self.w.writeAll("    __rig_drop: " ++ rt(.ErasedDrop) ++ ",\n");
        try self.w.writeAll("    __rig_clone: " ++ rt(.ErasedClone) ++ ",\n");
        try self.w.writeAll("    __rig_weak: " ++ rt(.ErasedWeak) ++ ",\n");
        try self.w.writeAll("    __rig_weak_drop: " ++ rt(.ErasedWeak) ++ ",\n");
        try self.w.writeAll("    __rig_upgrade: " ++ rt(.ErasedUpgrade) ++ ",\n");
        // The API's name, for `$name` of an object's type (`rig.typeName`).
        try self.w.print("\n    pub const " ++ runtime_names.decl(.name) ++ " = .{{ .module = \"{s}\", .name = \"{s}\" }};\n", .{ self.facts.nameModule(), sym.name });
        try self.w.writeAll("};\n\n");
        try self.w.print("pub fn __rig_table_{s}_of(comptime __rig_T: type, comptime __rig_W: type, comptime __rig_H: " ++ rt(.ApiHolding) ++ ") *const __rig_table_{s} {{\n", .{ sym.name, sym.name });
        try self.w.writeAll("    comptime " ++ rt(.isTable) ++ "(__rig_T, __rig_W, ");
        try self.writeApiTag(.{ .module_id = self.facts.moduleId(), .sym = id });
        try self.w.writeAll(");\n");
        try self.w.writeAll("    return &struct {\n");
        try self.w.print("        const __rig_table: __rig_table_{s} = .{{", .{sym.name});
        var n: usize = 0;
        for (entries) |e| {
            if (!tableHolds(e)) continue;
            try self.w.print(" .{f} = {f},", .{ ident(e.member), exactIdent(try self.fmt("__rig_entry_{s}", .{e.member})) });
            n += 1;
        }
        try self.w.writeAll(" .__rig_print = " ++ rt(.printErased) ++ "(__rig_T), .__rig_drop = " ++ rt(.dropErased) ++ "(__rig_T, __rig_H), .__rig_clone = " ++ rt(.cloneErased) ++ "(__rig_T, __rig_H), .__rig_weak = " ++ rt(.weakErased) ++ "(__rig_T, __rig_H), .__rig_weak_drop = " ++ rt(.weakDropErased) ++ "(__rig_T, __rig_H), .__rig_upgrade = " ++ rt(.upgradeErased) ++ "(__rig_T, __rig_H) };\n");
        if (n == 0) try self.w.writeAll("        comptime {\n            _ = @TypeOf(__rig_W);\n        }\n");
        for (entries) |e| {
            if (!tableHolds(e)) continue;
            const f = self.facts.types.get(e.fn_ty).function;
            const args = f.params[@min(1, f.params.len)..];
            try self.w.print("        fn {f}(", .{exactIdent(try self.fmt("__rig_entry_{s}", .{e.member}))});
            try self.writeEntrySignature(e, true);
            try self.w.writeAll(" {\n");
            // A method that consumes self takes the value out of the box,
            // whose memory is freed first: the entry owns nothing after,
            // so a method that fails drops self once, as its own.
            if (e.self_mode == .value) {
                try self.w.writeAll("            var __rig_self = " ++ rt(.erasedTake) ++ "(__rig_T, __rig_ptr);\n            const __rig_p = &__rig_self;\n");
            } else try self.w.print("            const __rig_p = " ++ rt(.erasedSelf) ++ "({s}__rig_T, __rig_ptr);\n", .{if (e.self_mode == .write) "*" else "*const "});
            try self.w.writeAll("            return ");
            const call = try self.fmt("__rig_W.{f}(" ++ rt(.selfArg) ++ "(__rig_W.{f}, __rig_p){s}", .{ ident(e.name), ident(e.name), if (args.len > 0) ", " else "" });
            var list: std.ArrayList(u8) = .empty;
            for (0..args.len) |i| try list.print(self.arena.allocator(), "{s}__rig_a{d}", .{ if (i > 0) ", " else "", i });
            // A fallible method's entry takes the slot, and passes it on
            // to a method that takes one (`rig.takesSlot`).
            if (self.facts.types.get(f.returns) == .fallible) {
                try self.w.print("if (comptime " ++ rt(.takesSlot) ++ "(__rig_W.{f}, {d})) {s}{s}, __rig_out) else {s}{s});\n", .{ ident(e.name), args.len + 1, call, list.items, call, list.items });
            } else if (e.result_out) {
                // A result through the caller's place: written there only
                // when there is one (`sema.TableEntry` `result_out`).
                try self.w.print(rt(.someOut) ++ "({s}{s}), __rig_res);\n", .{ call, list.items });
            } else try self.w.print("{s}{s});\n", .{ call, list.items });
            try self.w.writeAll("        }\n");
        }
        try self.w.print("    }}.__rig_table;\n}}\n\n", .{});
    }

    /// Whether an API's table holds an entry for `e`: a method that takes
    /// self as a read or write view, or consumed, which only a box
    /// gives (docs/design/apis.md, Stage 4).
    fn tableHolds(e: facts.TableEntry) bool {
        return e.self_mode != .none;
    }

    /// A table entry's parameters and result: the address of the value,
    /// then the method's parameters after self, the slot of a fallible
    /// method, and its result, or, for a result through the caller's
    /// place, the place and whether it was written; `named` writes the
    /// names an entry's body reads.
    fn writeEntrySignature(self: *Emitter, e: facts.TableEntry, named: bool) Error!void {
        const f = self.facts.types.get(e.fn_ty).function;
        if (named) try self.w.writeAll("__rig_ptr: ");
        try self.w.writeAll(switch (e.self_mode) {
            .write => rt(.ErasedWrite),
            .value => rt(.ErasedOwn),
            else => rt(.ErasedRead),
        });
        for (f.params[@min(1, f.params.len)..], 0..) |p, i| {
            try self.w.writeAll(", ");
            if (named) try self.w.print("__rig_a{d}: ", .{i});
            try self.emitTypeTy(p);
        }
        if (self.facts.types.get(f.returns) == .fallible) try self.w.writeAll(if (named) ", __rig_out: " ++ rt(.ErrSlot) else ", " ++ rt(.ErrSlot));
        if (e.result_out) {
            try self.w.writeAll(if (named) ", __rig_res: *" ++ rt(.Payload) ++ "(" else ", *" ++ rt(.Payload) ++ "(");
            try self.emitTypeTy(f.returns);
            try self.w.writeAll(")) bool");
            return;
        }
        try self.w.writeAll(") ");
        if (f.is_sub and f.returns == self.facts.types.void_id) try self.w.writeAll("void") else try self.emitTypeTy(f.returns);
    }

    /// `__rig_table_Shape`, or another module's `geo.__rig_table_Shape`:
    /// the table of API `api`.
    fn writeTableName(self: *Emitter, api: facts.ApiRef) Error!void {
        const sym = self.facts.layout(.apiSymbol, api) orelse return self.unsupported(.nil, "an API object of an unknown API");
        if (api.module_id != self.facts.moduleId()) {
            try self.writeModuleRef(api.module_id);
            try self.w.writeAll(".");
        }
        try self.w.print("__rig_table_{s}", .{sym.name});
    }

    /// What the generic takes for type parameter `sym` after it, as a
    /// parameter list goes on (`facts.handedFor`): `, comptime W_T_Shape:
    /// type` for a witness, and the bit of each `$plain`.
    fn writeWitnessParams(self: *Emitter, sym: SymbolId) Error!void {
        for (try self.handedFor(sym)) |h| {
            try self.w.print(", comptime {s}: ", .{try self.handedName(sym, h)});
            switch (h) {
                .table => try self.w.writeAll("type"),
                .plain => |b| try self.writePlainType(self.facts.symbols.items[b].assoc_of),
            }
        }
    }

    fn handedFor(self: *Emitter, sym: SymbolId) Error![]const facts.Handed {
        return self.facts.layout(.handedFor, .{ self.arena.allocator(), sym });
    }

    /// The name by which a body has what is handed to it for type parameter
    /// `sym`.
    fn handedName(self: *Emitter, sym: SymbolId, h: facts.Handed) Error![]const u8 {
        return switch (h) {
            .table => |api| self.witnessParamName(sym, api),
            .plain => |b| self.plainBitName(b),
        };
    }

    /// `__rig_plain_T`, or `@"__rig_plain_I.Source.Item"` for an
    /// associated type: the bit a generic takes of its parameter's
    /// `$plain`. Two APIs among the bounds may each give `I` an `Item`, so
    /// the name says which declares it.
    fn plainBitName(self: *Emitter, sym: SymbolId) Error![]const u8 {
        const s = self.facts.symbols.items[sym];
        const of = s.assoc_of orelse return self.fmt("__rig_plain_{s}", .{s.name});
        const base = self.facts.symbols.items[of.base].name;
        return self.fmt("{f}", .{exactIdent(try self.fmt("__rig_plain_{s}.{s}", .{ base, try self.assocMember(of) }))});
    }

    /// The type of the bit of a parameter's `$plain`, `bool`, or of its
    /// associated type `of`: a type of its own for each declaration, so
    /// that a call which passes the answer of another, or passes them in
    /// another order, stops the build (`rig.PlainOf`).
    fn writePlainType(self: *Emitter, of: ?facts.AssocOf) Error!void {
        const assoc = of orelse return self.w.writeAll("bool");
        try self.w.print("{s}(.{f})", .{ rt(.PlainOf), exactIdent(try self.assocMember(assoc)) });
    }

    /// An associated type by the API that declares it, `Mk.Item`.
    fn assocMember(self: *Emitter, of: facts.AssocOf) Error![]const u8 {
        return switch (of.api) {
            .user => |u| self.facts.layout(.apiMember, .{ self.arena.allocator(), u.api, of.name }),
            .iter => self.fmt("Iter.{s}", .{of.name}),
        };
    }

    /// What `$plain` gives where the bits come from the generic's own:
    /// `true`, `false`, or each leaf's bit joined by `and`. A lone bit is
    /// `@as(bool, b)`, a value: `_ = b` of the bare parameter, which the
    /// body reads too, is one Zig rejects as a pointless discard.
    fn writePlainBit(self: *Emitter, bit: facts.PlainBit) Error!void {
        switch (bit) {
            .known => |k| try self.w.writeAll(if (k) "true" else "false"),
            .unknown => try self.w.writeAll("@compileError(\"internal error: a `$plain` that is not known\")"),
            .leaves => |ls| {
                try self.w.writeAll(if (ls.len > 1) "(" else "@as(bool, ");
                for (ls, 0..) |l, i| {
                    if (i > 0) try self.w.writeAll(" and ");
                    try self.w.writeAll(try self.plainBitName(l));
                    if (self.facts.symbols.items[l].assoc_of != null) try self.w.writeAll(".yes");
                }
                try self.w.writeAll(")");
            },
        }
    }

    /// The bits `bits` passes after argument `arg` (`facts.PlainArg`).
    fn writePlainArgs(self: *Emitter, bits: []const facts.PlainArg, arg: usize) Error!void {
        for (bits) |b| if (b.arg == arg) {
            try self.w.writeAll(", ");
            if (b.of != null) {
                try self.writePlainType(b.of);
                try self.w.writeAll("{ .yes = ");
            }
            try self.writePlainBit(b.bit);
            if (b.of != null) try self.w.writeAll(" }");
        };
    }

    /// What is handed on for type parameter `sym`, which a body may not
    /// name: each witness is checked to be of the type and of the API it is
    /// taken for (`rig.isTable`), and each bit is read by its type, so Zig
    /// finds each used and none discarded in vain.
    fn discardWitnesses(self: *Emitter, sym: SymbolId, depth: u32) Error!void {
        var bits: usize = 0;
        for (try self.handedFor(sym)) |h| switch (h) {
            .table => |api| {
                try self.writeIndent(depth);
                try self.writeTableCheck(sym, api, try self.witnessParamName(sym, api));
                try self.w.writeAll("\n");
            },
            .plain => |b| {
                bits += 1;
                try self.writeIndent(depth);
                try self.w.print("_ = @TypeOf({s});\n", .{try self.plainBitName(b)});
            },
        };
        // A body may read only the bit of a parameter it tests.
        if (bits > 0) {
            try self.writeIndent(depth);
            try self.w.writeAll("_ = @TypeOf(");
            try self.writeTypeParam(sym);
            try self.w.writeAll(");\n");
        }
    }

    /// `comptime rig.isTable(T, W_T_Shape, .@"Shape");`: the witness `name`
    /// taken for type parameter `sym` and `api` is of both, or the build
    /// stops (`rig.isTable`).
    fn writeTableCheck(self: *Emitter, sym: SymbolId, api: facts.ApiRef, name: []const u8) Error!void {
        try self.w.writeAll("comptime " ++ rt(.isTable) ++ "(");
        try self.writeTypeParam(sym);
        try self.w.print(", {s}, ", .{name});
        try self.writeApiTag(api);
        try self.w.writeAll(");");
    }

    /// API `api` as the emitted Zig tells it from every other, by its module
    /// and name: `.@"lib.Shape"`.
    fn writeApiTag(self: *Emitter, api: facts.ApiRef) Error!void {
        try self.w.print(".{f}", .{exactIdent(try self.facts.layout(.apiTag, .{ self.arena.allocator(), api }))});
    }

    /// The witness parameters of the method named at `name_node` when it
    /// is declared under bounds on its type's parameters
    /// (`Field.owner_bounds`): `W_T_Shape` for each API of a program's own
    /// they reach (`facts.reachedApis`), and the check of each.
    fn ownerWitnessParams(self: *Emitter, name_node: Sexp) Error![]const OwnerTable {
        const nom = self.nominal orelse return &.{};
        if (name_node != .src or nom.sym == facts.symbol_invalid) return &.{};
        const sym = self.facts.symbols.items[nom.sym];
        const tparams = sym.type_params orelse return &.{};
        const field = for (sym.fields orelse return &.{}) |f| {
            if (f.is_method and f.decl_pos == name_node.src.pos) break f;
        } else return &.{};
        const a = self.arena.allocator();
        var out: std.ArrayList(OwnerTable) = .empty;
        for (field.owner_bounds) |b| {
            if (b.param >= tparams.len) return self.unsupported(name_node, "a bound on a parameter its type does not have");
            for (try self.facts.layout(.reachedApis, .{ a, b.user_apis })) |api| try out.append(a, .{
                .sym = tparams[b.param],
                .api = api,
                .name = try self.facts.layout(.ownerTableName, .{ a, tparams[b.param], api }),
            });
        }
        return out.items;
    }

    /// `W_T_Shape`: type parameter `sym`'s witness for `api`.
    fn witnessParamName(self: *Emitter, sym: SymbolId, api: facts.ApiRef) Error![]const u8 {
        if (self.facts.layout(.apiSymbol, api) == null) return self.unsupported(.nil, "a bound by an unknown API");
        return self.facts.layout(.witnessParamName, .{ self.arena.allocator(), sym, api });
    }

    /// A witness as a compile-time argument: a type parameter's own,
    /// `W_T_Shape`, or a conformance's namespace, `__rig_impl_Shape_Square`,
    /// another module's through that module, and a generic type's applied
    /// to its arguments and their witnesses.
    fn writeWitness(self: *Emitter, w: facts.Witness) Error!void {
        switch (w) {
            .param => |p| try self.w.writeAll(try self.witnessParamName(p.sym, p.api)),
            .conformance => |c| {
                if (c.module_id != self.facts.moduleId()) {
                    try self.writeModuleRef(c.module_id);
                    try self.w.writeAll(".");
                }
                try self.w.writeAll(try self.facts.layout(.witnessName, .{ self.arena.allocator(), c.module_id, c.index }));
                const found = self.facts.conformanceAt(c.module_id, c.index) orelse return self.unsupported(.nil, "a witness of an unknown conformance");
                switch (found.facts.types.get(found.conf.ty)) {
                    .parameterized_nominal, .slot => {},
                    else => return,
                }
                const args = try self.facts.layout(.conformanceArgs, .{ self.arena.allocator(), c.ty });
                if (args.len == 0) return self.unsupported(.nil, "a generic type's witness for another type");
                try self.w.writeAll("(");
                try self.writeArgsWithBits(args, c.args, self.facts.witnessBits(c.module_id, c.index, c.ty));
                try self.w.writeAll(")");
            },
        }
    }

    /// Type arguments `args`, each followed by the witnesses `ws` give it
    /// and the bits `bits` passes after it.
    fn writeArgsWithBits(self: *Emitter, args: []const TypeId, ws: []const facts.ArgWitness, bits: []const facts.PlainArg) Error!void {
        for (args, 0..) |arg, i| {
            if (i > 0) try self.w.writeAll(", ");
            try self.emitTypeTy(arg);
            for (ws) |aw| if (aw.arg == i) {
                try self.w.writeAll(", ");
                try self.writeWitness(aw.witness);
            };
            try self.writePlainArgs(bits, i);
        }
    }

    /// The arguments of `ty`, an instance of generic type `sym`: with the
    /// witnesses its bounds take, so one Rig type is one Zig type.
    fn emitTypeArgs(self: *Emitter, ty: TypeId, witnessed: bool, args: []const TypeId) Error!void {
        const bits = self.facts.typePlainBits(ty);
        if (!witnessed and bits.len == 0) return self.emitTypeList(args);
        const ws = if (witnessed) self.facts.typeWitnesses(ty) orelse return self.unsupported(.nil, "an instance of a generic type whose witnesses no check recorded") else &.{};
        try self.writeArgsWithBits(args, ws, bits);
    }

    /// The witness of each conformance this module writes: a namespace
    /// declared beside it, `__rig_impl_Shape_Square`, whose members name
    /// the type's methods, an addition's methods, and the defaults it
    /// takes. A generic type's, or an addition's under a bound, is a
    /// function of the type's arguments and the witnesses its bounds ask
    /// for.
    fn emitWitnesses(self: *Emitter) Error!void {
        for (self.facts.conformances(), 0..) |conf, i| try self.emitWitness(conf, @intCast(i));
    }

    fn emitWitness(self: *Emitter, conf: facts.Conformance, index: u32) Error!void {
        const a = self.arena.allocator();
        const name = try self.facts.layout(.witnessName, .{ a, self.facts.moduleId(), index });
        const params = self.witnessTypeParams(conf);
        try self.w.writeAll("\n");
        if (params.len > 0) {
            try self.w.print("pub fn {s}(", .{name});
            for (params, 0..) |p, i| {
                if (i > 0) try self.w.writeAll(", ");
                try self.w.print("comptime {f}: ", .{ident(self.facts.symbols.items[p].name)});
                // A compile-time value parameter (`Grid[n: Int, T]`) has
                // its type; a type parameter is a type, with its witnesses.
                if (self.facts.symbols.items[p].kind != .generic_param) {
                    try self.emitTypeTy(self.symType(p) orelse return self.unsupported(.nil, "an untyped compile-time parameter"));
                    continue;
                }
                try self.w.writeAll("type");
                try self.writeWitnessParams(p);
            }
            try self.w.writeAll(") type {\n");
            for (params) |p| {
                try self.w.print("    _ = @TypeOf({f});\n", .{ident(self.facts.symbols.items[p].name)});
                try self.discardWitnesses(p, 1);
            }
            try self.w.writeAll("    return struct {\n");
        } else try self.w.print("pub const {s} = struct {{\n", .{name});
        const depth: u32 = if (params.len > 0) 2 else 1;
        // Which APIs it is a table of, and whose (`rig.isTable`).
        try self.writeIndent(depth);
        try self.w.writeAll("pub const " ++ runtime_names.decl(.table_for) ++ " = ");
        try self.emitTypeTy(conf.ty);
        try self.w.writeAll(";\n");
        try self.writeIndent(depth);
        try self.w.writeAll("pub const " ++ runtime_names.decl(.table_of) ++ " = .{");
        for (try self.facts.layout(.reachedApis, .{ a, &.{conf.api} }), 0..) |api, i| {
            try self.w.writeAll(if (i == 0) " " else ", ");
            try self.writeApiTag(api);
        }
        try self.w.writeAll(" };\n");
        // What it gives each associated type, which a body bounded by the
        // API names through the witness (`W_S_Source.@"Source.Item"`), by
        // the API that declares it: two it builds on may each declare one
        // of a name, and a body bounded by either takes this witness.
        for (conf.assoc) |b| {
            if (b.ty == facts.type_invalid) return self.unsupported(.nil, "an associated type no method gives");
            try self.writeIndent(depth);
            try self.w.print("pub const {f} = ", .{ident(try self.facts.layout(.apiMember, .{ a, b.api, b.name }))});
            try self.emitTypeTy(b.ty);
            try self.w.writeAll(";\n");
        }
        // The first conformance an addition writes holds its methods, those
        // only the addition's other APIs declare included; the others name
        // them there (`addedHome`).
        const first: u32 = for (self.facts.conformances(), 0..) |c, i| {
            if (c.kind == .add and c.pos == conf.pos) break @intCast(i);
        } else index;
        if (conf.kind == .add) {
            var written: std.ArrayList([]const u8) = .empty;
            for (self.facts.conformances()) |c| {
                if (c.kind != .add or c.pos != conf.pos) continue;
                for (c.members) |m| {
                    if (m.from != .added) continue;
                    const seen = for (written.items) |n| {
                        if (std.mem.eql(u8, n, m.name)) break true;
                    } else false;
                    if (seen) continue;
                    try written.append(a, m.name);
                    if (self.addedHome(conf.pos, first, m.name) != index) continue;
                    const node = self.additionMethod(conf.pos, m.name) orelse return self.unsupported(.nil, "an addition's method without its declaration");
                    try self.emitAddedMethod(conf, node, depth);
                }
            }
        }
        for (conf.members, 0..) |m, k| switch (m.from) {
            .own => if (self.facts.unanswered(index, k)) |u| try self.writeUnanswered(m.name, u, false, depth) else {
                try self.writeIndent(depth);
                try self.w.print("pub const {f} = ", .{ident(m.name)});
                try self.emitTypeTy(conf.ty);
                try self.w.print(".{f};\n", .{ident(m.name)});
            },
            .added => if (self.facts.unanswered(index, k)) |u| try self.writeUnanswered(m.name, u, true, depth) else if (self.addedHome(conf.pos, first, m.name) != index) {
                try self.writeIndent(depth);
                try self.w.print("pub const {f} = {s}", .{ ident(m.name), try self.facts.layout(.witnessName, .{ a, self.facts.moduleId(), self.addedHome(conf.pos, first, m.name).? }) });
                if (params.len > 0) {
                    try self.w.writeAll("(");
                    for (params, 0..) |p, i| {
                        if (i > 0) try self.w.writeAll(", ");
                        try self.w.print("{f}", .{ident(self.facts.symbols.items[p].name)});
                        for (try self.handedFor(p)) |h| try self.w.print(", {s}", .{try self.handedName(p, h)});
                    }
                    try self.w.writeAll(")");
                }
                try self.w.print(".{f};\n", .{ident(m.name)});
            },
            .default => |api| {
                try self.writeIndent(depth);
                try self.w.print("pub const {f} = ", .{ident(m.name)});
                if (api.module_id != self.facts.moduleId()) {
                    try self.writeModuleRef(api.module_id);
                    try self.w.writeAll(".");
                }
                const api_sym = self.facts.layout(.apiSymbol, api) orelse return self.unsupported(.nil, "a default of an unknown API");
                try self.w.print("__rig_defaults_{s}(", .{api_sym.name});
                try self.emitTypeTy(conf.ty);
                const tables = self.facts.defaultTables(index, api);
                if (tables.len == 0) return self.unsupported(.nil, "a default whose type does not provide its API");
                for (tables) |t| {
                    try self.w.writeAll(", ");
                    try self.writeWitness(t.witness);
                }
                try self.writePlainArgs(self.facts.defaultBits(index, api), 0);
                try self.w.print(").{f};\n", .{ident(m.name)});
            },
        };
        try self.w.writeAll(if (params.len > 0) "    };\n}\n" else "};\n");
    }

    /// The conformance that holds method `name` of the addition at `pos`:
    /// its first, `first`, or the first a call can reach the method
    /// through where that one cannot (`facts.unanswered`); null for none.
    fn addedHome(self: *Emitter, pos: u32, first: u32, name: []const u8) ?u32 {
        for (self.facts.conformances()[first..], first..) |c, i| {
            if (c.kind != .add or c.pos != pos) continue;
            const reached = for (c.members, 0..) |m, k| {
                if (std.mem.eql(u8, m.name, name)) break self.facts.unanswered(i, k) == null;
            } else i == first;
            if (reached) return @intCast(i);
        }
        return null;
    }

    /// Method `name` of a witness, where a call through the API passes
    /// other bits than it takes (`sema.Unanswered`): an error of the
    /// build, which Zig gives only where it compiles such a call. Where
    /// the API builds on two that ask apart, the method can't mend it.
    fn writeUnanswered(self: *Emitter, name: []const u8, u: facts.Unanswered, added: bool, depth: u32) Error!void {
        const api = (self.facts.layout(.apiSymbol, u.api) orelse return self.unsupported(.nil, "a method of an unknown API")).name;
        const place = try self.shownPos(u.pos);
        const why = if (u.apart) |ref| apart: {
            const other = (self.facts.layout(.apiSymbol, ref) orelse return self.unsupported(.nil, "a method of an unknown API")).name;
            const by = (self.facts.layout(.apiSymbol, u.by) orelse return self.unsupported(.nil, "a method of an unknown API")).name;
            break :apart try self.fmt("{s}: `{s}.{s}` asks `$plain({s})` and `{s}.{s}` does not, and `{s}` builds on both, so no method `{s}` serves both; ask the same in `{s}.{s}` and `{s}.{s}`, or, where calls go through only one of the two, name `{s} + {s}` in place of `{s}`", .{ place, api, name, u.param, other, name, by, name, api, name, other, name, api, other, by });
        } else if (!u.asks)
            try self.fmt("{s}: `{s}.{s}` asks `$plain({s})`, and this `{s}` does not, so a call through `{s}` passes an answer it does not take; ask it here too, `_ = $plain({s})`", .{ place, api, name, u.param, name, api, u.param })
        else
            try self.fmt("{s}: `{s}` asks `$plain({s})`, itself or in what it calls, and a call through `{s}` does not pass the answer, since `{s}.{s}` does not ask; {s}", .{ place, name, u.param, api, api, name, if (added) "ask it in a generic function of its own, not in this method" else try self.fmt("call it by name, `x.{s}(...)`, or ask it in a generic function of its own", .{name}) });
        try self.writeIndent(depth);
        try self.w.print("pub const {f} = @compileError(\"{f}\");\n", .{ ident(name), std.zig.fmtString(why) });
    }

    /// The type parameters a witness takes: a generic type's, for a
    /// header, or an addition's own.
    fn witnessTypeParams(self: *Emitter, conf: facts.Conformance) []const SymbolId {
        if (conf.kind == .add) return conf.params;
        return switch (self.facts.types.get(conf.ty)) {
            .parameterized_nominal => |pn| (if (self.facts.layout(.owns, pn.sym)) self.facts else self.facts.foreign(pn.sym.module_id).?).symbols.items[pn.sym.sym].type_params orelse &.{},
            else => &.{},
        };
    }

    /// The method `name` of the addition written at `pos`.
    fn additionMethod(self: *Emitter, pos: u32, name: []const u8) ?Sexp {
        for (self.additions.items) |add| {
            if (self.facts.node(.startOf, add) != pos) continue;
            for (ir.rest(add, .members)) |m| {
                if (!m.isKind(.fun) and !m.isKind(.sub)) continue;
                if (std.mem.eql(u8, self.srcText(ir.get(m, .name)), name)) return m;
            }
        }
        return null;
    }

    /// An addition's method, in its witness: a method of the type it adds
    /// the API to, `@` a view of that type.
    fn emitAddedMethod(self: *Emitter, conf: facts.Conformance, node: Sexp, depth: u32) Error!void {
        const prev = self.nominal;
        defer self.nominal = prev;
        self.nominal = try self.nominalOf("@This()", conf.self_sym, &.{node});
        try self.emitMethods(&.{node}, depth);
    }

    /// `x.area()` or `Shape.area(x)` through a witness: `W.area(self,
    /// args)`, self given as the method takes it (`emitWitnessSelf`).
    fn emitWitnessCall(self: *Emitter, call: Sexp, s: facts.Dispatch.Static) Error!void {
        try self.writeWitnessMethod(s);
        try self.w.writeAll("(");
        if (!s.self_arg) {
            const recv = self.facts.node(.selfOf, call) orelse return self.unsupported(call, "a call through a witness without its self");
            try self.emitWitnessSelf(recv, s);
        }
        try self.emitArgsAfter(call, !s.self_arg);
        try self.w.writeAll(")");
    }

    /// `s.area(args)` or `Shape.area(s, args)` through an API object's
    /// table (docs/design/apis.md, Stage 4): `s.vt.area(s.ptr, args)`, the
    /// slot a `!` or `catch` gives after the arguments of a fallible
    /// method. A self other than a name is evaluated once, into a
    /// constant of the call's own block. A result through the caller's
    /// place (`sema.TableEntry` `result_out`) goes into a hidden local
    /// of that block, which the entry writes only when there is one:
    /// `var __rig_res_N = rig.outPlace(O); break ... rig.packOut(O,
    /// s.vt.hit(s.ptr, args, &__rig_res_N), &__rig_res_N)`.
    fn emitObjectCall(self: *Emitter, call: Sexp, d: facts.Dispatch.Dynamic) Error!void {
        const recv_node = if (d.self_arg) ir.Call.args(call)[0] else self.facts.node(.selfOf, call) orelse return self.unsupported(call, "a call through an API object without its self");
        const recv = viewedPlace(recv_node);
        var buf: Writer.Allocating = .init(self.arena.allocator());
        {
            const saved = self.w;
            self.w = &buf.writer;
            defer self.w = saved;
            try self.emitExpr(recv);
        }
        const direct = recv == .src;
        const out = self.facts.resultOut(d);
        const id = self.nextId();
        const name = if (direct) buf.written() else try self.hiddenStorage(recv, .api_object, .copy, .{ .id = id });
        const res = if (out) try self.hiddenStorage(call, .result_place, .owned, .{ .id = id }) else "";
        if (!direct or out) try self.w.print("(__rig_call_{d}: {{ ", .{id});
        if (!direct) try self.w.print("const {s} = {s}; ", .{ name, buf.written() });
        if (out) {
            const result = self.typeOf(call) orelse return self.unsupported(call, "an untyped call through an API object");
            try self.w.print("var {s} = " ++ rt(.outPlace) ++ "(", .{res});
            try self.emitTypeTy(result);
            try self.w.print("); break :__rig_call_{d} " ++ rt(.packOut) ++ "(", .{id});
            try self.emitTypeTy(result);
            try self.w.writeAll(", ");
        } else if (!direct) try self.w.print("break :__rig_call_{d} ", .{id});
        try self.w.print("{s}.vt.{f}({s}.ptr", .{ name, ident(self.facts.tableMember(d)), name });
        try self.emitArgsAfter(call, true);
        if (out) try self.w.print(", &{s}), &{s}", .{ res, res });
        try self.w.writeAll(")");
        if (!direct or out) try self.w.writeAll("; })");
    }

    /// `W.area`: the method of the witness a call reaches.
    fn writeWitnessMethod(self: *Emitter, s: facts.Dispatch.Static) Error!void {
        try self.writeWitness(s.witness);
        try self.w.print(".{f}", .{ident(s.method)});
    }

    /// The self of a call through a witness: a value it consumes, moved
    /// in; otherwise self's address, which `rig.selfArg` gives as
    /// the method takes self, a pointer or a copy.
    fn emitWitnessSelf(self: *Emitter, recv: Sexp, s: facts.Dispatch.Static) Error!void {
        if (s.self_mode == .value) return self.emitExpr(recv);
        try self.w.writeAll(rt(.selfArg) ++ "(");
        try self.writeWitnessMethod(s);
        try self.w.writeAll(", ");
        try self.emitSelfAddress(recv, s);
        try self.w.writeAll(")");
    }

    /// The address of the self of a call through a witness, or of the
    /// view it is, as a task's method self is given (`emitTask`).
    fn emitSelfAddress(self: *Emitter, recv: Sexp, s: facts.Dispatch.Static) Error!void {
        const saved = self.read_place;
        defer self.read_place = saved;
        self.read_place = s.self_mode != .write;
        try self.emitAddressOf(viewedPlace(recv));
    }

    /// The fields and variants of the nominal type being emitted, in
    /// declaration order.
    fn nominalFields(self: *Emitter) []const facts.Field {
        return self.facts.symbols.items[self.nominal.?.sym].fields orelse &.{};
    }

    /// The runtime's hooks into the methods by which the type being
    /// emitted gives `==`, hashing, ordering, or printing a meaning of its
    /// own (docs/design/apis.md, Stage 2): `rig.eql`, `rig.hash`,
    /// `rig.order`, and `print` call them for the type, and for it as a
    /// part of another value, at every level.
    fn emitOwnApis(self: *Emitter, depth: u32) Error!void {
        const sym = self.facts.symbols.items[self.nominal.?.sym];
        const view = rt(.viewOf) ++ "(@This(), a), " ++ rt(.viewOf) ++ "(@This(), b)";
        if (facts.syntax.ownApiMethod(sym, .Eq) != null) {
            try self.writeIndent(depth);
            try self.w.print("pub fn " ++ runtime_names.decl(.own_eq) ++ "(a: *const @This(), b: *const @This()) bool {{ return @This().eq({s}); }}\n", .{view});
        }
        if (facts.syntax.ownApiMethod(sym, .Ord) != null) {
            try self.writeIndent(depth);
            try self.w.print("pub fn " ++ runtime_names.decl(.own_order) ++ "(a: *const @This(), b: *const @This()) " ++ rt(.Order) ++ " {{ return @This().order({s}); }}\n", .{view});
        }
        if (facts.syntax.ownApiMethod(sym, .Print) != null) {
            try self.writeIndent(depth);
            try self.w.writeAll("pub fn " ++ runtime_names.decl(.own_print) ++ "(a: *const @This(), out: *" ++ rt(.Printer) ++ ") void { @This().print(" ++ rt(.viewOf) ++ "(@This(), a), out); }\n");
        }
        if (facts.syntax.ownApiMethod(sym, .Hash) != null) {
            try self.writeIndent(depth);
            try self.w.writeAll("pub fn " ++ runtime_names.decl(.own_hash) ++ "(a: *const @This()) u64 { var h: " ++ rt(.Hasher) ++ " = .{}; @This().hash_into(" ++ rt(.viewOf) ++ "(@This(), a), &h); return h.state; }\n");
        }
    }

    /// `pub const __rig_name = .{ .module = "geo", .name = .{ "Point" } };`:
    /// the type being emitted as sema's printer spells it, for `$name` of
    /// a type parameter (`rig.typeName`): its module (`Facts.nameModule`), and
    /// its spelling, a generic type's at the parameters of each instance
    /// (`.{ "Pair[", A, ", ", B, "]" }`).
    fn emitRigName(self: *Emitter, depth: u32) Error!void {
        const sym = self.nominal.?.sym;
        const a = self.arena.allocator();
        const spelling = if (self.facts.symbols.items[sym].type_params != null)
            try self.facts.layout(.formatGenericSelfMarked, .{ a, sym })
        else
            try self.facts.layout(.formatTypeValue, .{ a, facts.Type{ .nominal = self.facts.refOf(sym) } });
        try self.writeIndent(depth);
        try self.w.print("pub const " ++ runtime_names.decl(.name) ++ " = .{{ .module = \"{s}\", .name = ", .{self.facts.nameModule()});
        try self.writeSpelling(spelling, .parts, null);
        try self.w.writeAll(" };\n");
        try self.emitRepr(depth);
    }

    /// `pub const __rig_repr: rig.Repr = .{ ... };`: how the checkers
    /// classify the type being emitted, which the runtime's mirrors read
    /// (`rig.Repr`): whether it drops (`sema.typeHasDropGlue`), whether a
    /// read view copies it (`sema.viewByValue`), whether a table of it is
    /// reserved as zeros (`sema.tableFill`, `rig.Table`), whether it is
    /// word-sized (`sema.wordBits`), and whether it is an enum of one word
    /// (`sema.isWordEnum`). A generic type's instances differ in the first
    /// two, which it leaves to the runtime.
    fn emitRepr(self: *Emitter, depth: u32) Error!void {
        const sym = self.nominal.?.sym;
        const ty: ?TypeId = if (self.facts.symbols.items[sym].type_params == null) self.facts.types.find(.{ .nominal = self.facts.refOf(sym) }) else null;
        const zeros = self.facts.layout(.declFill, sym) == .zeros;
        const word = self.facts.layout(.wordBitsOfSym, sym) != null;
        const one_word = self.facts.layout(.isWordEnum, sym);
        if (ty == null and !zeros and !word and !one_word) return;
        try self.writeIndent(depth);
        try self.w.writeAll("pub const " ++ runtime_names.decl(.repr) ++ ": " ++ rt(.Repr) ++ " = .{");
        var sep: []const u8 = " ";
        if (ty) |t| {
            try self.w.print(" .drops = {}, .copied = {}", .{ self.facts.layout(.typeHasDropGlue, t), self.facts.layout(.viewByValue, t) });
            sep = ", ";
        }
        if (zeros) {
            try self.w.print("{s}.zeros = true", .{sep});
            sep = ", ";
        }
        if (word) {
            try self.w.print("{s}.word_sized = true", .{sep});
            sep = ", ";
        }
        if (one_word) try self.w.print("{s}.one_word = true", .{sep});
        try self.w.writeAll(" };\n");
    }

    fn emitFields(self: *Emitter, depth: u32) Error!void {
        for (self.nominalFields()) |f| {
            if (f.is_method or f.is_variant) continue;
            try self.writeIndent(depth);
            try self.w.print("{f}: ", .{ident(f.name)});
            try self.emitTypeTy(f.ty);
            // A 64-bit word inside a plain object keeps the four-byte
            // alignment its two halves had, so the object keeps its size.
            if (!self.nominal.?.word and self.facts.wordAlignedField(f.ty)) try self.w.writeAll(" align(4)");
            // A default made as the program runs is no Zig default: each
            // value's is made where the value is (`emitFieldInit`).
            if (f.default) |d| if (!self.facts.madeDefault(d)) {
                try self.w.writeAll(" = ");
                try self.emitDefault(self.facts, d, f.ty, true);
            };
            try self.w.writeAll(",\n");
        }
        try self.emitMade(depth);
    }

    /// `pub fn __rig_made() @This()`: the value of an object whose every
    /// field has a default, one of them made as the program runs
    /// (`Facts.madeDefault`), which a table's slot starts as
    /// (`rig.Table`).
    fn emitMade(self: *Emitter, depth: u32) Error!void {
        var any = false;
        for (self.nominalFields()) |f| {
            if (f.is_method or f.is_variant) continue;
            const d = f.default orelse return;
            if (self.facts.madeDefault(d)) any = true;
        }
        if (!any) return;
        try self.writeIndent(depth);
        try self.w.writeAll("pub fn " ++ runtime_names.decl(.made) ++ "() @This() {\n");
        try self.writeIndent(depth + 1);
        try self.w.writeAll("return .");
        try self.emitFieldInit(&.{}, self.nominalFields(), .{ .facts = self.facts, .this = true });
        try self.w.writeAll(";\n");
        try self.writeIndent(depth);
        try self.w.writeAll("}\n");
    }

    /// Variants of a tagged union: bare → `void`, a payload → a struct
    /// of its fields.
    fn emitUnionVariants(self: *Emitter, depth: u32) Error!void {
        for (self.nominalFields()) |v| {
            if (!v.is_variant) continue;
            try self.writeIndent(depth);
            try self.w.print("{f}: ", .{ident(v.name)});
            const fields = v.payload orelse &.{};
            if (fields.len == 0) {
                try self.w.writeAll("void");
            } else {
                try self.w.writeAll("struct { ");
                for (fields, 0..) |f, i| {
                    if (i > 0) try self.w.writeAll(", ");
                    try self.w.print("{f}: ", .{ident(f.name)});
                    try self.emitTypeTy(f.ty);
                }
                try self.w.writeAll(" }");
            }
            try self.w.writeAll(",\n");
        }
    }

    /// Methods of a nominal type, and its `drop` body.
    fn emitMethods(self: *Emitter, members: []const Sexp, depth: u32) Error!void {
        for (members) |m| {
            const head = m.kind() orelse continue;
            if (head != .fun and head != .sub and head != .drop_decl) continue;
            try self.w.writeAll("\n");
            try self.writeIndent(depth);
            const prev_indent = self.indent;
            self.indent = depth;
            defer self.indent = prev_indent;
            if (head == .drop_decl) {
                try self.emitDropDecl(m);
            } else {
                try self.emitFun(m);
            }
        }
    }

    /// Every body emit writes, `root`'s, the ownership checker walked
    /// (`SemContext.walked_bodies`): one it missed would run unchecked.
    fn expectWalked(self: *Emitter, root: Sexp) Error!void {
        if (self.facts.walkedBody(root)) return;
        const at = diag.lineCol(self.source, self.facts.node(.startOf, root));
        std.debug.print("{d}:{d}: internal error: the ownership checker never walked this body; please report it\n", .{ at.line, at.col });
        return error.Unsupported;
    }

    /// What stops the build where the body `root` declares, named `name`, is
    /// compiled at an instance the ownership checker did not ask
    /// (`ownership/again.zig`); empty for a body it need not ask.
    fn askedLine(self: *Emitter, root: Sexp, name: []const u8) Error![]const u8 {
        const tvars = self.facts.askedParams(root) orelse return "";
        const pos = self.facts.node(.startOf, root);
        var out: std.Io.Writer.Allocating = .init(self.arena.allocator());
        self.uses_module = true;
        try out.writer.print("comptime " ++ rt(.asked) ++ "(__rig_module, \"{f}\", \"{f}\", \"" ++ asked_list ++ "\", .{{", .{ std.zig.fmtString(try self.shownPlace(root)), std.zig.fmtString(name), self.facts.moduleId(), pos });
        const saved = self.w;
        defer self.w = saved;
        self.w = &out.writer;
        for (tvars) |s| {
            try self.writeTypeParam(s);
            try self.w.writeAll(", ");
        }
        try out.writer.writeAll("});");
        return out.written();
    }

    /// The name of the list of instances asked of the generic body at a
    /// position of a module (`rig.asked`).
    const asked_list = "__rig_asked_{d}_{d}";

    /// The instances this module asked of each generic body
    /// (`SemContext.asked_bodies`).
    fn emitAsked(self: *Emitter) Error!void {
        const asked = self.facts.askedBodies();
        for (asked.keys(), asked.values()) |body, instances| {
            try self.w.print("\npub const " ++ asked_list ++ " = .{{", .{ body.module, body.pos });
            for (instances.items) |args| {
                try self.w.writeAll(" .{");
                for (args) |t| try self.w.print(" {s},", .{try self.typeText(t)});
                try self.w.writeAll(" },");
            }
            try self.w.writeAll(" };\n");
        }
    }

    /// `(drop_decl params block)`: the body becomes `__rig_user_drop`, and
    /// `__rig_drop` runs it and then drops every field.
    fn emitDropDecl(self: *Emitter, node: Sexp) Error!void {
        try self.expectWalked(node);
        const nom = self.nominal.?.name;
        // A large frame is never inlined into `__rig_drop`'s.
        try self.w.print("{s}fn __rig_user_drop(self: *{s}) void ", .{ if (self.facts.isLargeOwner(node)) "noinline " else "", nom });
        const params = ir.DropDecl.params(node);
        self.fun = .{ .name = try self.methodName("drop"), .params = params, .asked = try self.askedLine(node, "drop") };
        try self.pushScope();
        try self.bindParams(params, false);
        try self.enterLine(node);
        try self.emitBlock(ir.DropDecl.body(node));
        try self.leaveLine();
        try self.popScope();
        try self.w.writeAll("\n\n");
        try self.line("pub fn " ++ runtime_names.decl(.drop) ++ "(self: *{s}) void {{", .{nom});
        try self.line("    self.__rig_user_drop();", .{});
        try self.line("    " ++ rt(.dropFields) ++ "(self);", .{});
        try self.line("}}", .{});
    }

    // -------------------------------------------------------------------------
    // Functions
    // -------------------------------------------------------------------------

    /// `rig.exitStatus(`, marked with the place of `main`, `node`.
    fn emitExitStatus(self: *Emitter, node: Sexp) Error!void {
        try self.enterLine(node);
        try self.w.writeAll(rt(.exitStatus) ++ "(");
        try self.leaveLine();
    }

    /// What a trace names function `name` by: `Box.take` for a method.
    fn methodName(self: *Emitter, name: []const u8) Error![]const u8 {
        const nom = self.nominal orelse return name;
        return if (nom.rig_name.len > 0) self.fmt("{s}.{s}", .{ nom.rig_name, name }) else name;
    }

    /// `(fun name params returns body)` / `(sub name params _ body)`.
    fn emitFun(self: *Emitter, node: Sexp) Error!void {
        const start = self.w.end;
        try self.emitFunWhole(node);
        try self.checkOlderViews(node, start);
    }

    /// In a self-checking compiler, and in a sanitized build, each pair
    /// of `SemContext.older_views` this text, from `start`, declares: the
    /// younger name's storage ends with its Zig block, and the older
    /// one's drop reads it, so both are declared in one block.
    fn checkOlderViews(self: *Emitter, node: Sexp, start: usize) Error!void {
        if (self.older_names.count() == 0) return;
        defer self.older_names.clearRetainingCapacity();
        // Without its place marks, which no Zig token holds.
        const text = try self.arena.allocator().dupeSentinel(u8, (try placeSites(self.arena.allocator(), self.w.buffered()[start..])).zig, 0);
        for (self.facts.layout(.olderViews, .{})) |v| {
            const older = self.older_names.get(v.older) orelse continue;
            const younger = self.older_names.get(v.younger) orelse continue;
            if (!try declaredTogether(self.allocator, text, older, younger)) {
                return self.unsupported(node, try self.fmt("`{s}`, which views the younger `{s}`: Zig ends the storage of `{s}` before the drop of `{s}`", .{ older, younger, younger, older }));
            }
        }
    }

    fn emitFunWhole(self: *Emitter, node: Sexp) Error!void {
        try self.expectWalked(node);
        const name_node = ir.get(node, .name);
        const name = self.srcText(name_node);
        const params = ir.get(node, .params);
        const body = ir.get(node, .body);
        const f = self.facts.layout(.fnType, self.facts.node(.typeOf, name_node)) orelse return self.unsupported(name_node, "an untyped function");
        // Only the root module's `main` is the program's entry point.
        const is_main = self.facts.is_root and self.nominal == null and std.mem.eql(u8, name, "main");
        const return_ty: ?TypeId = if (f.returns == self.facts.types.void_id) null else f.returns;
        // `main` may fail out of the program (`!`, `sub main()!`, `-> Int!`),
        // and `fun main() -> Int` returns its exit status.
        const main_fails = is_main and (contains(body, &.{.propagate}) or rig.subFails(node) or (return_ty != null and self.facts.types.get(return_ty.?) == .fallible));
        const main_status = is_main and !f.is_sub;

        const tparams = facts.syntax.tparamsOf(node);
        const inlined = self.facts.isInlined(name_node);
        const marker = facts.syntax.markerOf(node);
        const entry_check = self.yield_checks and self.facts.hasEntryCheck(name_node);
        // A function that always panics is cold, as a `rarely` one is,
        // so a call of it is laid out off the path that does not.
        const cold = marker == .rarely or (marker == .none and !is_main and rig.alwaysPanics(body));
        self.fun = .{ .name = try self.methodName(name), .return_ty = return_ty, .params = params, .tparams = tparams, .leak_check = is_main, .inlined = inlined, .cold = cold, .rarely = facts.syntax.funRarely(node), .entry_check = entry_check, .asked = try self.askedLine(node, name) };
        // `main` holds the slot its failure's fields go in.
        // (A `main` that declares no failure but uses `!` fails with any
        // error.)
        const main_fields = if (return_ty) |r| (if (self.facts.types.get(r) == .fallible) self.failsWithFields(r) else true) else true;
        if (is_main and main_fails and main_fields) {
            self.fun.main_slot = true;
            self.fun.has_out = true;
            self.fun.out_unmarked = true;
        }

        // The runtime's panic handler flushes buffered `print` output
        // first; its Zig options leave each thread's alternate signal
        // stack to it (`rig.AltStack`).
        if (is_main) try self.w.writeAll("pub const panic = " ++ rt(.panic) ++ ";\npub const std_options = " ++ rt(.std_options) ++ ";\n\n");
        // A `main` that can fail is canceled by an interrupt or SIGTERM
        // (`rig.cancelOnInterrupt`, `Config.interrupt`); one that cannot
        // keeps their default.
        if (main_fails) self.interrupt = true;
        // `main` is the body of a Zig `main` that runs it on the stack the
        // runtime maps (`rig.onOwnStack`), then reports a failure as Rig
        // shows errors (`rig.failMain`) or sets the exit status
        // (`rig.exitStatus`), after every drop and the leak check.
        // A `main` whose failure may carry fields runs its body with the
        // slot they go in (`__rig_fail_main`), which shows the failure and
        // drops them after the body's drops and defers, before `finish`.
        // A status outside 0..255 panics outside the body: at `main` itself,
        // which is marked around the `exitStatus` that checks it.
        if (self.fun.main_slot) {
            const ret = if (main_status) "u8" else "void";
            try self.w.print("pub fn main(__rig_init: std.process.Init.Minimal) {s} {{\n    return " ++ rt(.onOwnStack) ++ "(__rig_fail_main, .{{__rig_init}});\n}}\n\n", .{ret});
            try self.w.print("fn __rig_fail_main(__rig_init: std.process.Init.Minimal) {s} {{\n    var __rig_main_slot: " ++ rt(.ErrData) ++ " = undefined;\n", .{ret});
            try self.w.writeAll("    const result = __rig_run_main(__rig_init, " ++ rt(.failSlot) ++ "(&__rig_main_slot)) catch |__rig_failed| {\n        " ++ rt(.reportFailure) ++ "(__rig_failed, &__rig_main_slot);\n        " ++ rt(.finish) ++ "();\n        " ++ rt(.failMainReported) ++ "(__rig_failed);\n    };\n    " ++ rt(.finish) ++ "();\n");
            try self.w.writeAll("    return ");
            if (main_status) try self.emitExitStatus(node);
            try self.w.writeAll(if (main_status) "result);\n}\n\n" else "result;\n}\n\n");
            try self.w.writeAll("fn __rig_run_main(");
        } else if (is_main) {
            const catches = if (!main_fails) "" else " catch |__rig_failed| " ++ rt(.failMain) ++ "(__rig_failed)";
            const run = rt(.onOwnStack) ++ "(__rig_run_main, .{__rig_init})";
            if (main_status) {
                try self.w.writeAll("pub fn main(__rig_init: std.process.Init.Minimal) u8 {\n    return ");
                try self.emitExitStatus(node);
                try self.w.print("{s}{s});\n}}\n\n", .{ run, catches });
            } else try self.w.print("pub fn main(__rig_init: std.process.Init.Minimal) void {{\n    {s}{s};\n}}\n\n", .{ run, catches });
            try self.w.writeAll("fn __rig_run_main(");
        } else {
            // `called` and `rarely` stay out of line (SPEC, "Function
            // markers"): `noinline`, never left to LLVM, which inlines a
            // cold function whose body is small enough.
            const kept = marker == .called or marker == .rarely or self.facts.isLargeFrame(name_node);
            try self.w.print("pub {s}fn {f}(", .{ if (inlined) "inline " else if (kept) "noinline " else "", ident(name) });
        }
        // Zig hands the arguments and environment only to `main`.
        if (is_main) try self.w.writeAll(if (self.fun.main_slot) "__rig_init: std.process.Init.Minimal, __out: " ++ rt(.ErrSlot) else "__rig_init: std.process.Init.Minimal");
        try self.pushScope();
        defer self.popScope() catch {};
        // Compile-time parameters come first, after a method's self,
        // which Zig's method call syntax needs first; a built-in type's
        // method the prelude declares is never called so, and its self
        // may name them.
        try self.bindParams(tparams, false);
        try self.bindParams(params, inlined);
        const ps = params.items();
        const recv: usize = @intFromBool(self.nominal != null and !self.facts.isBuiltinOwner(self.nominal.?.sym) and ps.len > 0 and self.isSelfParam(ps[0]));
        // A method under bounds on its type's parameters takes a witness
        // for each that names an API of a program's own, after self.
        self.fun.owner_witnesses = try self.ownerWitnessParams(name_node);
        var n: usize = 0;
        // The arguments a cut function passes on to the unit that owns it.
        var args: std.Io.Writer.Allocating = .init(self.arena.allocator());
        for ([_][]const Sexp{ ps[0..recv], tparams.items(), ps[recv..] }, 0..) |group, g| {
            if (g == 1) for (self.fun.owner_witnesses) |w| {
                if (n > 0) try self.w.writeAll(", ");
                n += 1;
                try self.w.print("comptime {s}: type", .{w.name});
            };
            for (group) |p| {
                if (n > 0) try self.w.writeAll(", ");
                n += 1;
                try self.emitParam(p, g == 1);
                const local = self.localOf(facts.syntax.paramNameNode(p).?).?;
                try args.writer.print("{s}{s}", .{ if (args.written().len > 0) ", " else "", if (local.param_name.len > 0) local.param_name else local.zig_name });
            }
        }
        // A function that may fail with fields stores them through the
        // slot its caller gives it, last.
        if (!is_main and self.failsWithFields(return_ty)) {
            self.fun.has_out = true;
            self.fun.out_unmarked = true;
            try self.w.writeAll(if (n > 0) ", __out: " ++ rt(.ErrSlot) else "__out: " ++ rt(.ErrSlot));
            try args.writer.print("{s}__out", .{if (args.written().len > 0) ", " else ""});
        }
        if (!is_main) if (self.facts.splitUnitOf(name_node)) |unit| try self.emitCut(name, unit, args.written());
        try self.w.writeAll(") ");
        if (self.code_section and !inlined) try self.w.writeAll("linksection(" ++ rt(.preempt_section) ++ ") ");
        if (main_fails) {
            // `anyerror!void`, `anyerror!i64`: whether or not `-> Int!` says so.
            try self.w.writeAll("anyerror!");
            try self.emitTypeTy(if (main_status) self.facts.types.int_id else self.facts.types.void_id);
        } else if (return_ty) |r| try self.emitTypeTy(r) else try self.w.writeAll(if (self.facts.neverReturns(name_node)) "noreturn" else "void");
        try self.w.writeAll(" ");
        try self.enterLine(node);
        // A `sub` yields no value, even one that may fail (`Void!`).
        if (return_ty != null and !f.is_sub) try self.emitValueBody(body) else try self.emitBlock(body);
        try self.leaveLine();
        try self.w.writeAll("\n");
    }

    /// A function a split build cuts (`units.decide`): in every unit but
    /// the one that owns it, its body is a call of that unit's, which
    /// Zig analyzes in place of the rest (`rig.split.call`); at compile
    /// time, its body runs. The owner exports it at the end of the module
    /// (`cut_exports`). Whether Zig can pass its arguments and result
    /// between units is `rig.split.away`'s to say, alike in every unit.
    fn emitCut(self: *Emitter, name: []const u8, unit: u16, args: []const u8) Error!void {
        var sym: std.Io.Writer.Allocating = .init(self.arena.allocator());
        try sym.writer.print("rigx_{s}", .{self.split_stem});
        const owner = if (self.nominal) |nom| nom.name else "";
        for ([_][]const u8{ owner, name }) |part| if (part.len > 0) {
            try sym.writer.writeAll("__");
            for (part) |c| {
                if (std.ascii.isAlphanumeric(c) or c == '_') try sym.writer.writeByte(c) else try sym.writer.print("_{x:0>2}", .{c});
            }
        };
        const zig_name = try self.fmt("{f}", .{ident(name)});
        self.fun.cut_reads = true;
        self.fun.cut = try self.fmt("if (!@inComptime() and comptime " ++ rt(.split) ++ ".away(@This().{s}, {d})) return " ++ rt(.split) ++ ".call(@This().{s}, \"{s}\", .{{{s}}});", .{ zig_name, unit, zig_name, sym.written(), args });
        const path = if (owner.len > 0) try self.fmt("{s}.{s}", .{ owner, zig_name }) else zig_name;
        try self.cut_exports.append(self.allocator, try self.fmt(rt(.split) ++ ".exportFn({s}, \"{s}\", {d});", .{ path, sym.written(), unit }));
    }

    /// Bind each parameter in the current scope. An owned value (or one
    /// holding a Cell) is copied into a `var` at the top of the body, so
    /// it can be dropped or changed; the Zig parameter then gets a
    /// generated name. An owning `_` is dropped under a hidden name.
    fn bindParams(self: *Emitter, params: Sexp, inlined: bool) Error!void {
        if (params != .list) return;
        for (params.items()) |p| {
            const name_node = facts.syntax.paramNameNode(p) orelse continue;
            const sym = self.facts.node(.symbolOf, name_node) orelse continue;
            const rig_name = self.srcText(name_node);
            // A type parameter, `comptime T: type`, is a name even when
            // it is `_`: the type's name spells it (`emitRigName`).
            if (self.facts.symbols.items[sym].kind == .generic_param) {
                _ = try self.declare(.{ .sym = sym, .zig_name = if (std.mem.eql(u8, rig_name, "_")) try self.fmt("{f}", .{ident(rig_name)}) else "" }, rig_name);
                continue;
            }
            const ty = self.symType(sym) orelse return self.unsupported(p, "an untyped parameter");
            const unused = std.mem.eql(u8, rig_name, "_");
            var local: Local = .{ .sym = sym, .ty = ty };
            if (!self.isPtrViewTy(ty)) local.kind = self.holdOf(sym);
            if (local.kind != null) {
                local.guard = self.resourceGuard(sym);
                if (unused) local.zig_name = try self.fresh("__rig_unused");
            }
            if (local.kind == .value or local.kind == .optional) {
                local.param_name = try self.fmt("__rig_arg_{d}", .{self.nextId()});
            } else if (inlined and !unused) {
                // Self, `@`, comes in as `__rig_in_self`, so a
                // parameter named `self` takes a number.
                local.param_name = if (std.mem.eql(u8, rig_name, "@"))
                    "__rig_in_self"
                else if (std.mem.eql(u8, rig_name, "self"))
                    try self.fmt("__rig_in_{d}", .{self.nextId()})
                else
                    try self.fmt("__rig_in_{s}", .{rig_name});
                local.launder = true;
            }
            if (self.varOf(name_node, .held_header) != null) {
                local.held = name_node;
                if (local.param_name.len == 0) local.param_name = if (isPlainIdent(rig_name)) try self.fmt("__rig_viewed_{s}", .{rig_name}) else try self.fmt("__rig_viewed_{d}", .{self.nextId()});
            }
            _ = try self.declare(local, rig_name);
        }
    }

    /// `name: T` in a signature; `comptime` for a compile-time parameter,
    /// and `comptime T: type` for a type parameter.
    fn emitParam(self: *Emitter, p: Sexp, ct: bool) Error!void {
        const local = self.localOf(facts.syntax.paramNameNode(p).?).?;
        const name = if (local.param_name.len > 0) local.param_name else local.zig_name;
        try self.w.print("{s}{s}: ", .{ if (ct) "comptime " else "", name });
        if (self.facts.symbols.items[local.sym].kind == .generic_param) {
            try self.w.writeAll("type");
            return self.writeWitnessParams(local.sym);
        }
        try self.emitTypeTy(local.ty.?);
    }

    /// A method's self: `?@`, `!@`, or `<@`.
    fn isSelfParam(self: *Emitter, p: Sexp) bool {
        return std.mem.eql(u8, facts.syntax.paramName(self.source, p) orelse "", "@");
    }

    /// Statements at the top of a function body: the cold hint of a
    /// `rarely` function, then the evaluation budget
    /// (`rig.eval_quota`) unless it is inline; in `main`,
    /// `rig.start` and the deferred `rig.finish()` (flush output,
    /// check for leaks), then parameter copies and guards, and discards
    /// for unused parameters.
    fn emitFunPrologue(self: *Emitter) Error!void {
        // Zig charges every inline call, ours and the runtime's alike, and
        // every compile-time loop in an inlined body, to one budget per
        // function it emits code for, shared with all the inline calls in
        // it; an inline function's body runs on its caller's. So every
        // function that is not inline raises its budget first.
        if (self.fun.quota) {
            self.fun.quota = false;
            if (self.fun.cold) try self.line("@branchHint(.cold);", .{});
            if (self.fun.cut.len > 0) {
                // No Rig place: the function's frame is the one in the unit
                // that owns it.
                const marked = self.line_marks.items.len > 0;
                if (marked) try self.endPlaces();
                try self.line("{s}", .{self.fun.cut});
                if (marked) try self.writeMark(&self.line_marks.items[self.line_marks.items.len - 1], true);
                self.fun.cut = "";
            }
            if (!self.fun.inlined) try self.line("@setEvalBranchQuota(" ++ rt(.eval_quota) ++ ");", .{});
            if (self.fun.asked.len > 0) try self.line("{s}", .{self.fun.asked});
            if (self.fun.entry_check) try self.line(rt(.tickCall) ++ "();", .{});
        }
        if (self.fun.leak_check) {
            self.fun.leak_check = false;
            try self.line(rt(.start) ++ "(__rig_init);", .{});
            if (!self.fun.main_slot) try self.line("defer " ++ rt(.finish) ++ "();", .{});
        }
        if (self.fun.out_unmarked) {
            self.fun.out_unmarked = false;
            try self.line("_ = &{s};", .{self.fun.out_name});
        }
        if (self.fun.unused_env.len > 0) {
            try self.line("_ = {s};", .{self.fun.unused_env});
            self.fun.unused_env = "";
        }
        const tparams = self.fun.tparams;
        self.fun.tparams = .nil;
        const params = self.fun.params orelse Sexp.nil;
        self.fun.params = null;
        for ([_]Sexp{ tparams, params }) |group| for (group.items()) |p| {
            const local = self.localOf(facts.syntax.paramNameNode(p) orelse continue) orelse continue;
            try self.bindParamLocal(local);
        };
        for (tparams.items()) |p| {
            const local = self.localOf(facts.syntax.paramNameNode(p) orelse continue) orelse continue;
            try self.discardWitnesses(local.sym, self.indent);
        }
        const owner_ws = self.fun.owner_witnesses;
        self.fun.owner_witnesses = &.{};
        for (owner_ws) |w| {
            try self.writeIndent(self.indent);
            try self.writeTableCheck(w.sym, w.api, w.name);
            try self.w.writeAll("\n");
        }
        // A closure its callee calls at most once marks its environment
        // called: the call owns what the environment held, which the
        // environment drops only when it was never called.
        if (self.fun.once_env.len > 0) {
            try self.line("{s}.__rig_called = true;", .{self.fun.once_env});
            self.fun.once_env = "";
        }
        const once_caps = self.fun.once_caps;
        self.fun.once_caps = &.{};
        for (once_caps) |sym| try self.bindParamLocal(self.localBySym(sym) orelse continue);
    }

    /// Whether `sym` is a type parameter that the top of the body names,
    /// used or not, in its `askedLine` or the check of a table handed on for
    /// it (`discardWitnesses`): Zig refuses a discard of what is used.
    fn namedAtTop(self: *Emitter, sym: SymbolId) Error!bool {
        if (self.facts.symbols.items[sym].kind != .generic_param) return false;
        if (self.fun.asked.len > 0) return true;
        for (try self.handedFor(sym)) |h| if (h == .table) return true;
        return false;
    }

    /// A parameter's local, or a capture a closure called once takes,
    /// copied into its binding at the top of the body, and its drop
    /// armed (`emitFunPrologue`).
    fn bindParamLocal(self: *Emitter, local: *Local) Error!void {
        if (local.held) |at| {
            // The header is held in a local for the body and written back
            // on every way out (`held_header`); the name views it.
            const held = try self.hiddenStorage(at, .held_header, .copy, if (isPlainIdent(local.zig_name)) .{ .named = local.zig_name } else .next);
            try self.line("var {s} = {s}.*;", .{ held, local.param_name });
            try self.line("defer {s}.* = {s};", .{ local.param_name, held });
            try self.line("const {s} = &{s};", .{ local.zig_name, held });
        } else if (local.param_name.len > 0) {
            // Zig analyzes an inlined body at each call, so an argument
            // known at compile time would be known inside; `rig.rt`
            // keeps the arithmetic and the indexing on it checked when
            // the program runs, as in a function that is called.
            if (local.launder) {
                try self.line("const {s} = " ++ rt(.rt) ++ "({s});", .{ local.zig_name, local.param_name });
            } else if (self.fun.inlined) {
                try self.line("var {s} = " ++ rt(.rt) ++ "({s});", .{ local.zig_name, local.param_name });
            } else try self.line("var {s} = {s};", .{ local.zig_name, local.param_name });
        }
        if (local.guard != .none) {
            try self.writeIndent(self.indent);
            try self.emitGuard(local);
            try self.w.writeAll("\n");
        } else if (!self.facts.layout(.isUsed, local.sym) and !std.mem.eql(u8, local.zig_name, "_") and !(self.fun.cut_reads and local.param_name.len == 0) and !try self.namedAtTop(local.sym)) {
            // Zig discards no error by value, so an error, or a value
            // whose type an instance gives (which may be one), is
            // discarded by address.
            const by_address = if (local.ty) |ty| self.isErrorSetTy(ty) or self.facts.layout(.containsTypeVar, ty) else false;
            try self.line("_ = {s}{s};", .{ if (by_address) "&" else "", local.zig_name });
        }
    }

    // =========================================================================
    // Scopes and names
    // =========================================================================

    fn pushScope(self: *Emitter) Error!void {
        try self.scopes.append(self.allocator, .{});
    }

    fn popScope(self: *Emitter) Error!void {
        var top = self.scopes.pop() orelse return;
        var i = top.locals.items.len;
        while (i > 0) {
            i -= 1;
            const l = top.locals.items[i];
            if (l.shadowed) |prev| {
                self.local_by_sym.putAssumeCapacity(l.sym, prev);
            } else {
                _ = self.local_by_sym.remove(l.sym);
            }
            const uses = self.local_names.getPtr(l.zig_name).?;
            uses.* -= 1;
            if (uses.* == 0) _ = self.local_names.remove(l.zig_name);
        }
        top.locals.deinit(self.allocator);
        for (top.flags.items) |k| _ = self.flag_names.remove(k);
        top.flags.deinit(self.allocator);
    }

    /// Declare `local` in the innermost scope, choosing its Zig name from
    /// `rig_name` unless one is given. Returns the stored entry.
    fn declare(self: *Emitter, local: Local, rig_name: []const u8) Error!*Local {
        if (self.scopes.items.len == 0) try self.pushScope();
        var l = local;
        // A pointer view is held as a pointer wherever it is bound.
        if (l.ty) |t| if (self.isPtrViewTy(t)) {
            l.is_ptr = true;
        };
        if (l.zig_name.len == 0) l.zig_name = try self.zigNameFor(rig_name);
        if (l.guard == .flag and l.flag.len == 0) {
            // Named from the local's Zig name, which no visible local
            // shares, or by a number no name of the program's can be.
            l.flag = if (isPlainIdent(l.zig_name)) try self.fmt("__rig_alive_{s}", .{l.zig_name}) else try self.fmt("__rig_alive_{d}", .{self.nextId()});
        }
        // A field moved out of the local is dropped behind a flag of its
        // own, numbered as no name of the program's can be.
        if (l.kind != null and l.parts.len == 0) {
            const parts = self.facts.layout(.fieldMoves, l.sym);
            if (parts.len > 0) {
                const flags = try self.arena.allocator().alloc([]const u8, parts.len);
                for (flags) |*f| f.* = try self.fmt("__rig_part_{d}", .{self.nextId()});
                l.parts = parts;
                l.part_flags = flags;
            }
        }
        if ((self_check or self.poison) and self.facts.symbols.items[l.sym].kind != .param) for (self.facts.layout(.olderViews, .{})) |v| {
            if (v.older == l.sym or v.younger == l.sym) try self.older_names.put(self.allocator, l.sym, l.zig_name);
        };
        const scope: u32 = @intCast(self.scopes.items.len - 1);
        const top = &self.scopes.items[scope];
        const ref: LocalRef = .{ .scope = scope, .index = @intCast(top.locals.items.len) };
        const latest = try self.local_by_sym.getOrPut(self.allocator, l.sym);
        l.shadowed = if (latest.found_existing) latest.value_ptr.* else null;
        latest.value_ptr.* = ref;
        const uses = try self.local_names.getOrPut(self.allocator, l.zig_name);
        uses.value_ptr.* = if (uses.found_existing) uses.value_ptr.* + 1 else 1;
        try top.locals.append(self.allocator, l);
        return &top.locals.items[ref.index];
    }

    /// The local an identifier leaf denotes, if it names one.
    fn localOf(self: *Emitter, leaf: Sexp) ?*Local {
        const sym = self.facts.node(.symbolOf, leaf) orelse return null;
        return self.localBySym(sym);
    }

    fn localBySym(self: *Emitter, sym: SymbolId) ?*Local {
        const ref = self.local_by_sym.get(sym) orelse return null;
        return &self.scopes.items[ref.scope].locals.items[ref.index];
    }

    /// A Zig name for a new binding: the Rig name (escaped if needed)
    /// unless that would shadow a visible Zig name.
    fn zigNameFor(self: *Emitter, rig_name: []const u8) Error![]const u8 {
        if (std.mem.eql(u8, rig_name, "_")) return "_";
        const base = try self.fmt("{f}", .{ident(rig_name)});
        if (!self.nameTaken(base)) return base;
        // The new name is the emitter's (`__rig_local_x_3`), so no name of
        // the program's can be it.
        return self.fresh(if (rig.isPlainName(rig_name)) try self.fmt("__rig_local_{s}", .{rig_name}) else "__rig_hidden");
    }

    /// Whether a Zig name is visible where a binding is being declared:
    /// a module-level name, the nominal type being emitted or one of its
    /// methods, or a local. Every name compared is a Zig name
    /// (`ident`), as Zig compares them.
    fn nameTaken(self: *Emitter, zig_name: []const u8) bool {
        if (self.module_names.contains(zig_name)) return true;
        if (self.nominal) |n| {
            if (std.mem.eql(u8, n.name, zig_name)) return true;
            if (n.zig_methods.contains(zig_name)) return true;
        }
        return self.local_names.contains(zig_name);
    }

    fn fresh(self: *Emitter, base: []const u8) Error![]const u8 {
        while (true) {
            self.counter += 1;
            const name = try self.fmt("{s}_{d}", .{ base, self.counter });
            if (!self.nameTaken(name)) return name;
        }
    }

    /// How a hidden storage location's name ends (`hiddenStorage`).
    const StorageSuffix = union(enum) {
        /// A fresh number: `__rig_tmp_7`.
        next,
        /// The number of the construct it belongs to: `__rig_recv_3`.
        id: u32,
        /// That number and its place there: `__rig_arg_3_1`.
        pair: [2]u32,
        /// A name no local has: `__rig_whole`, `__rig_whole_4`.
        fresh,
        /// A copy of the storage named here: `__rig_opt_5_v`.
        copy_of: []const u8,
        /// The name of the binding it serves, a plain identifier no
        /// other local has: `__rig_header_out`.
        named: []const u8,
    };

    /// The Zig name of the hidden storage of `kind` emit makes for
    /// `node`, held `by` (`lir.Var`). Every hidden storage location is
    /// named here: lowering must have made its var, held the same way, or
    /// emit would make storage the ownership checker did not walk.
    fn hiddenStorage(self: *Emitter, node: Sexp, kind: facts.StorageKind, by: facts.StorageBy, suffix: StorageSuffix) Error![]const u8 {
        const fact = try self.needVar(node, kind);
        // A statement's slot is declared before it runs; its value is
        // written where the temporary is.
        if (fact.by != by) return self.unsupported(node, "hidden storage held other than its var says");
        const base: []const u8 = switch (kind) {
            .temp => "__rig_tmp",
            .header_value => "__rig_hdr",
            .held => "__rig_held",
            .taken => "__rig_src",
            .iterator => "__rig_it",
            .element => "__rig_elem",
            .range_start => "__rig_i",
            .range_end => "__rig_end",
            .range_more => "__rig_more",
            .subject => "__rig_subject",
            .whole => "__rig_whole",
            .payload => "__rig_payload",
            .as_value => "__rig_opt",
            .viewed => "__rig_viewed",
            .erased_copy => "__rig_erased",
            .leaf => "__rig_leaf",
            .error_value => "__rig_err",
            .argument => "__rig_arg",
            .self => "__rig_recv",
            .environment, .closure_env => "__rig_env",
            .invoked => "__rig_fn",
            .new_value => "__rig_new",
            .base => "__rig_base",
            .index => "__rig_ix",
            .slot => "__rig_slot",
            .api_object => "__rig_obj",
            .results, .result_place => "__rig_res",
            .held_header => "__rig_header",
            .task_record => "__rig_task",
            // The storage of these is another's: the header's value, the
            // capture it copies, or Zig's (`zigTemporary`, `emitDiscard`).
            .header_copy, .as_copy, .zig_temp, .discard => "",
        };
        return switch (suffix) {
            .next => self.fmt("{s}_{d}", .{ base, self.nextId() }),
            .id => |id| self.fmt("{s}_{d}", .{ base, id }),
            .pair => |p| self.fmt("{s}_{d}_{d}", .{ base, p[0], p[1] }),
            .fresh => self.fresh(base),
            .copy_of => |of| self.fmt("{s}_v", .{of}),
            .named => |n| self.fmt("{s}_{s}", .{ base, n }),
        };
    }

    /// Take the address of `node`, a value Zig holds for its statement in
    /// no slot: lowering must have made its var (`zig_temp`), so the checker
    /// knew emit reaches it there.
    fn zigTemporary(self: *Emitter, node: Sexp) Error!void {
        if ((try self.needVar(node, .zig_temp)).by != .owned) return self.unsupported(node, "a Zig temporary held other than its var says");
    }

    /// A decision made before emit (`answer`), which emit only reads: one
    /// not made is an internal error.
    fn need(self: *Emitter, found: anytype, node: Sexp) Error!@typeInfo(@TypeOf(found)).optional.child {
        return found orelse self.unsupported(node, "a decision no checker made: " ++ @typeName(@TypeOf(found)));
    }

    fn nextId(self: *Emitter) u32 {
        self.counter += 1;
        return self.counter;
    }

    fn fmt(self: *Emitter, comptime f: []const u8, args: anytype) Error![]const u8 {
        return self.arena.allocator().print(f, args);
    }

    // =========================================================================
    // Resource guards
    // =========================================================================

    /// `defer ...` that drops `local` at scope exit.
    fn emitGuard(self: *Emitter, local: *const Local) Error!void {
        const kind = local.kind orelse return;
        // A flag for each field a use may move out, which its move
        // clears; set again where the field is assigned.
        for (local.part_flags) |f| {
            try self.w.print("var {s} = true;\n", .{f});
            try self.writeIndent(self.indent);
        }
        switch (local.guard) {
            .none => for (local.part_flags) |f| try self.w.print("_ = &{s};", .{f}),
            .scope => {
                try self.w.writeAll("defer ");
                try self.writeLocalDrop(local, kind);
                try self.w.writeAll(";");
            },
            .flag => {
                // The defer clears the flag itself, so the flag is a mutated
                // `var` even when nothing consumes the binding.
                try self.w.print("var {s} = true;\n", .{local.flag});
                try self.writeIndent(self.indent);
                try self.w.print("defer if ({s}) {{ {s} = false; ", .{ local.flag, local.flag });
                try self.writeLocalDrop(local, kind);
                try self.w.writeAll("; };");
            },
        }
    }

    /// Drop `local`'s value: only the fields it still holds when a use
    /// may move some out (`Local.parts`), each behind its flag.
    fn writeLocalDrop(self: *Emitter, local: *const Local, kind: ResourceKind) Error!void {
        if (local.parts.len == 0) return self.writeDrop(local.zig_name, kind);
        try self.w.print(rt(.dropParts) ++ "(&{s}, ", .{local.zig_name});
        try self.writeParts(local, "");
        try self.w.writeAll(")");
    }

    /// Whether a field of `local` a use may move out is at or below `path`.
    fn partsBelow(_: *Emitter, local: *const Local, path: []const u8) bool {
        for (local.parts) |p| if (partUnder(p, path) != null) return true;
        return false;
    }

    /// `&.{ "a", "a.b" }, &.{ f1, f2 }`: the paths of `local`'s fields
    /// moved out at or below `under` (`""` for all of them), relative to
    /// it, and their flags.
    fn writeParts(self: *Emitter, local: *const Local, under: []const u8) Error!void {
        try self.w.writeAll("&.{");
        var n: usize = 0;
        for (local.parts) |p| if (partUnder(p, under)) |rel| {
            try self.w.print("{s} \"", .{if (n > 0) "," else ""});
            try writeZigPath(self.w, rel);
            try self.w.writeAll("\"");
            n += 1;
        };
        try self.w.writeAll(" }, &.{");
        n = 0;
        for (local.parts, local.part_flags) |p, f| if (partUnder(p, under) != null) {
            try self.w.print("{s} {s}", .{ if (n > 0) "," else "", f });
            n += 1;
        };
        try self.w.writeAll(" }");
    }

    /// A path of Rig field names as the Zig struct names those fields
    /// (`rig.writeZigIdent`), which `rig.dropParts` compares with them: a
    /// field Zig would take for its own is renamed `debug'`.
    fn writeZigPath(w: *Writer, path: []const u8) Error!void {
        var it = std.mem.splitScalar(u8, path, '.');
        var first = true;
        while (it.next()) |name| {
            if (!first) try w.writeAll(".");
            first = false;
            try w.writeAll(name);
            if (rig.zigRenames(name)) try w.writeAll("'");
        }
    }

    /// Path `p` relative to `under`: `""` for `under` itself, `b` for
    /// `a.b` under `a`; null when `p` is not at or below `under`.
    fn partUnder(p: []const u8, under: []const u8) ?[]const u8 {
        if (under.len == 0) return p;
        if (std.mem.eql(u8, p, under)) return "";
        if (p.len > under.len and std.mem.startsWith(u8, p, under) and p[under.len] == '.') return p[under.len + 1 ..];
        return null;
    }

    /// The local a field path names, `p` of `p.a.b`, and the path below
    /// it, `a.b`, when the local has fields a use may move out.
    fn partsOf(self: *Emitter, e: Sexp) Error!?struct { local: *Local, path: []const u8 } {
        if (!e.isKind(.member)) return null;
        var fields: std.ArrayList([]const u8) = .empty;
        var p = e;
        while (p.isKind(.member)) : (p = ir.Member.object(p)) {
            const name = ir.Member.name(p);
            if (name != .src) return null;
            try fields.append(self.arena.allocator(), self.srcText(name));
        }
        if (p != .src) return null;
        const local = self.localOf(p) orelse return null;
        if (local.parts.len == 0) return null;
        std.mem.reverse([]const u8, fields.items);
        return .{ .local = local, .path = try std.mem.join(self.arena.allocator(), ".", fields.items) };
    }

    /// How a resource binding's drop is armed: behind an alive flag when
    /// it may be consumed first.
    fn resourceGuard(self: *Emitter, sym: SymbolId) Guard {
        const v = self.lowered.?.bindingOf(sym) orelse return .scope;
        return if (v.flag) .flag else .scope;
    }

    /// `var _h = base`, for a `header` that holds the value it makes of
    /// which its subject is a part (`SemContext.heldBaseOf`), dropped
    /// where the block the caller opened around the construct ends.
    /// Until the caller restores the returned hoisted count, emitting
    /// the base reads `_h`.
    fn emitHeld(self: *Emitter, header: Sexp) Error!usize {
        const base = self.facts.node(.heldBaseOf, header) orelse return self.unsupported(header, "a held header without its base");
        const mark = self.hoisted.items.len;
        const name = try self.hiddenStorage(header, .held, .owned, .next);
        try self.writeIndent(self.indent);
        try self.w.print("var {s} = ", .{name});
        try self.emitBare(base);
        try self.w.writeAll(";\n");
        try self.poisonAtExit(name);
        if (try self.dropOf(header, .held)) |kind| {
            try self.writeIndent(self.indent);
            try self.w.writeAll("defer ");
            try self.writeDrop(name, kind);
            try self.w.writeAll(";\n");
        } else try self.line("_ = &{s};", .{name});
        try self.hoisted.append(self.allocator, .{ .node = base, .name = name });
        return mark;
    }

    fn writeDrop(self: *Emitter, place: []const u8, kind: ResourceKind) Error!void {
        switch (kind) {
            .shared => try self.w.print("{s}.dropStrong()", .{place}),
            .weak => try self.w.print("{s}.dropWeak()", .{place}),
            .value, .optional => try self.w.print(rt(.drop) ++ "(&{s})", .{place}),
        }
    }

    /// The alive flag that must be cleared when `local`'s value leaves.
    fn consumeFlag(local: *const Local) ?[]const u8 {
        return if (local.guard == .flag) local.flag else null;
    }

    // =========================================================================
    // Blocks and statements
    // =========================================================================

    /// The statements of a block, or a lone statement as a list of one.
    fn stmtsOf(self: *Emitter, body: Sexp) Error![]const Sexp {
        if (body.isKind(.block)) return ir.Block.stmts(body);
        return self.arena.allocator().dupe(Sexp, &.{body});
    }

    fn openBrace(self: *Emitter) Error!void {
        try self.w.writeAll("{\n");
        self.indent += 1;
        try self.pushScope();
    }

    fn closeBrace(self: *Emitter) Error!void {
        try self.popScope();
        self.indent -= 1;
        try self.writeIndent(self.indent);
        try self.w.writeAll("}");
    }

    /// `{ stmts }` for a statement-position block.
    fn emitBlock(self: *Emitter, body: Sexp) Error!void {
        try self.openBrace();
        try self.emitFunPrologue();
        try self.emitStmts(try self.stmtsOf(body));
        try self.closeBrace();
    }

    fn emitStmts(self: *Emitter, stmts: []const Sexp) Error!void {
        for (stmts) |stmt| {
            try self.writeIndent(self.indent);
            try self.beginLine(stmt);
            defer self.endLine();
            try self.emitMarkedStmt(stmt);
            try self.w.writeAll("\n");
        }
        // Each statement's mark ended the one before it; the last ends here.
        if (stmts.len > 0) try self.markOuter();
    }

    /// A function body whose last expression statement is its value.
    fn emitValueBody(self: *Emitter, body: Sexp) Error!void {
        try self.openBrace();
        try self.emitFunPrologue();
        const stmts = try self.stmtsOf(body);
        const last = stmts.len - 1;
        try self.emitStmts(stmts[0..last]);
        try self.writeIndent(self.indent);
        if (self.yieldsValue(stmts[last])) {
            try self.enterLine(stmts[last]);
            defer self.leaveLine() catch {};
            const first = self.temp_slots.items.len;
            defer self.temp_slots.shrinkRetainingCapacity(first);
            const erased = self.erased_slots.items.len;
            defer self.erased_slots.shrinkRetainingCapacity(erased);
            try self.emitFlag(stmts[last]);
            try self.emitErasedSlots(stmts[last]);
            try self.emitTempSlots(stmts[last]);
            const flat = try self.openFlat(first);
            try self.w.writeAll("return ");
            try self.emitReturnValue(stmts[last]);
            try self.w.writeAll(";");
            try self.closeFlat(flat);
        } else {
            try self.emitStmt(stmts[last]);
        }
        try self.w.writeAll("\n");
        try self.closeBrace();
    }

    /// A statement, with the slots of the owning temporaries it drops at
    /// its end: declared before it, each with a `defer` for an exit from
    /// inside it (a failure, a jump), and dropped right after it.
    fn emitStmt(self: *Emitter, sexp: Sexp) Error!void {
        try self.beginLine(sexp);
        try self.emitMarkedStmt(sexp);
        self.endLine();
        try self.markOuter();
    }

    /// `emitStmt` after the mark of its place (`beginLine`).
    fn emitMarkedStmt(self: *Emitter, sexp: Sexp) Error!void {
        // A statement inside a block whose value is a view held by
        // pointer (`emitWriteViewPtr`) is not that value: what it yields,
        // a `break` or a `return`, says itself whether it is a pointer.
        const saved_ptr = self.ptr_tail;
        defer self.ptr_tail = saved_ptr;
        self.ptr_tail = false;
        try self.emitFlag(sexp);
        const erased = self.erased_slots.items.len;
        defer self.erased_slots.shrinkRetainingCapacity(erased);
        try self.emitErasedSlots(sexp);
        const first = self.temp_slots.items.len;
        try self.emitTempSlots(sexp);
        // A `defer`'s one statement is its own, but Zig defers a
        // statement and not a declaration: its slots come first.
        if (sexp.isKind(.@"defer") or sexp.isKind(.@"errdefer")) try self.emitTempSlots(ir.get(sexp, .body));
        defer self.temp_slots.shrinkRetainingCapacity(first);
        const flat = try self.openFlat(first);
        try self.emitStmtOnly(sexp);
        try self.closeFlat(flat);
        if (isTerminatingStmt(sexp)) return;
        // The last made is dropped first, as the `defer`s would.
        var i = self.temp_slots.items.len;
        while (i > first) {
            i -= 1;
            try self.writeTempDrop(self.temp_slots.items[i].name);
        }
    }

    /// Start the text of the statement whose slots begin at `first` in
    /// `temp_slots`. When lowering flattened any of its temporaries, the
    /// text is held while each such temporary's value is written into
    /// its slot apart (`emitValue`), and `closeFlat` writes those
    /// assignments ahead of the text: `__rig_tmp_1 = v;
    /// __rig_tmp_1_live = true; f(__rig_tmp_1);`.
    fn openFlat(self: *Emitter, first: usize) Error!?Flat {
        const slots = self.temp_slots.items[first..];
        for (slots) |t| {
            if (t.flat) break;
        } else return null;
        const bufs = try self.arena.allocator().create([2]Writer.Allocating);
        bufs.* = .{ .init(self.arena.allocator()), .init(self.arena.allocator()) };
        for (slots) |*t| if (t.flat) {
            t.pre = &bufs[0].writer;
        };
        const f: Flat = .{ .saved = self.w, .bufs = bufs };
        self.w = &bufs[1].writer;
        return f;
    }

    fn closeFlat(self: *Emitter, flat: ?Flat) Error!void {
        const f = flat orelse return;
        self.w = f.saved;
        try self.w.writeAll(f.bufs.?[0].written());
        // The values ended in the place of what they are in; the text after
        // them is the statement's.
        const n = self.line_marks.items.len;
        if (n > 0) try self.writeMark(&self.line_marks.items[n - 1], true);
        try self.w.writeAll(f.bufs.?[1].written());
    }

    fn writeTempDrop(self: *Emitter, name: []const u8) Error!void {
        try self.w.print(" if ({s}_live) {{ {s}_live = false; " ++ rt(.drop) ++ "(&{s}); }}", .{ name, name, name });
        if (self.poison) try self.w.print(" " ++ rt(.poison) ++ "(&{s});", .{name});
    }

    /// Declare a slot for each copy an API object in statement `stmt`
    /// views (`erasedCopies`), before the statement, so it lives to its
    /// block's end: `var __rig_erased_3: Point = undefined;`.
    fn emitErasedSlots(self: *Emitter, stmt: Sexp) Error!void {
        var nodes: std.ArrayList(Sexp) = .empty;
        try self.erasedCopies(stmt, &nodes);
        for (nodes.items) |n| {
            const key = erasedKey(n) orelse continue;
            if (self.erasedSlot(n) != null) continue;
            const e = self.facts.node(.erasureOf, n) orelse continue;
            const name = try self.hiddenStorage(n, .erased_copy, .copy, .next);
            try self.w.print("var {s}: ", .{name});
            try self.emitTypeTy(e.from);
            try self.w.writeAll(" = undefined; ");
            try self.erased_slots.append(self.allocator, .{ .key = key, .name = name });
        }
    }

    /// Whether statement `stmt` erases a value to an API object of a copy
    /// (`erasedCopies`), whose slot a block declares.
    fn hasErasedCopies(self: *Emitter, stmt: Sexp) Error!bool {
        var nodes: std.ArrayList(Sexp) = .empty;
        try self.erasedCopies(stmt, &nodes);
        return nodes.items.len > 0;
    }

    /// The values of statement `e` that an API object views a copy of,
    /// each held in an `erased_copy` var (`sema.Erasure.copy`), outside
    /// the blocks and closures it holds, whose statements are emitted on
    /// their own.
    fn erasedCopies(self: *Emitter, e: Sexp, out: *std.ArrayList(Sexp)) Error!void {
        if (e.isKind(.block) or e.isKind(.lambda)) return;
        if (self.varOf(e, .erased_copy) != null) try out.append(self.arena.allocator(), e);
        if (e == .list) for (e.items()) |c| try self.erasedCopies(c, out);
    }

    fn erasedSlot(self: *Emitter, n: Sexp) ?[]const u8 {
        const key = erasedKey(n) orelse return null;
        for (self.erased_slots.items) |s| if (s.key == key) return s.name;
        return null;
    }

    /// Declare a slot for each owning temporary in statement `stmt` (not
    /// in the blocks or closures it holds, whose statements are emitted
    /// on their own, or in its headers, which are their own statements:
    /// `openHeader`) that has none yet, inline before the statement.
    fn emitTempSlots(self: *Emitter, stmt: Sexp) Error!void {
        for (self.lowered.?.tempsOf(stmt)) |temp| {
            if (self.tempSlot(temp) != null) continue;
            // A template's temporary is a buffer of its text.
            const buffer = if (self.varOf(temp, .temp)) |st| st.by == .buffer else false;
            const name = try self.hiddenStorage(temp, .temp, if (buffer) .buffer else .owned, .next);
            try self.w.print("var {s}: ", .{name});
            if (buffer) try self.w.writeAll(rt(.TextBuf)) else try self.emitTypeTy(self.typeOf(temp) orelse return self.unsupported(temp, "an untyped temporary"));
            try self.w.print(" = undefined; var {s}_live = false; ", .{name});
            if (self.poison) try self.w.print("defer " ++ rt(.poison) ++ "(&{s}); ", .{name});
            try self.w.print("defer if ({s}_live) " ++ rt(.drop) ++ "(&{s}); ", .{ name, name });
            try self.temp_slots.append(self.allocator, .{ .node = temp.list.id, .name = name, .flat = self.lowered.?.isFlat(temp) });
        }
    }

    /// Whether `e` is an owning temporary its statement drops: lowering
    /// made it a `temp` var.
    fn dropsTemp(self: *Emitter, e: Sexp) bool {
        return self.varOf(e, .temp) != null;
    }

    fn tempSlot(self: *Emitter, node: Sexp) ?TempSlot {
        if (node != .list) return null;
        for (self.temp_slots.items) |t| if (t.node == node.list.id) return t;
        return null;
    }

    /// Start header `e` (`facts.syntax.isHeaderOf`), its own statement: when it
    /// makes temporaries, a block holds their slots, whose `defer`s drop
    /// them as the block yields the header's value, `(label: { slots
    /// break :label e; })`. The caller writes the value, then calls
    /// `closeHeader`.
    fn openHeader(self: *Emitter, e: Sexp) Error!Header {
        return self.openHeaderBy(e, .copy);
    }

    /// `openHeader` for a block that yields `by`: the header's value
    /// (`copy`), or the address of the place a construct's subject
    /// reaches (`pointer`, `emitSubjectPtr`).
    fn openHeaderBy(self: *Emitter, e: Sexp, by: facts.StorageBy) Error!Header {
        const first = self.temp_slots.items.len;
        if (self.lowered.?.tempsOf(e).len == 0) return .{ .first = first };
        const label = try self.hiddenStorage(e, .header_value, by, .next);
        try self.w.print("({s}: {{ ", .{label});
        try self.emitTempSlots(e);
        const flat = try self.openFlat(first);
        try self.w.print("break :{s} ", .{label});
        return .{ .label = label, .first = first, .flat = flat };
    }

    fn closeHeader(self: *Emitter, h: Header) Error!void {
        if (h.flat) |f| try self.closeFlat(f);
        if (h.label.len > 0) try self.w.writeAll("; })");
        self.temp_slots.shrinkRetainingCapacity(h.first);
    }

    /// Header `e`'s value, as `emitBare` writes it.
    fn emitHeader(self: *Emitter, e: Sexp) Error!void {
        const h = try self.openHeader(e);
        try self.emitBare(e);
        try self.closeHeader(h);
    }

    /// The header over construct subject `e` makes temporaries, and its
    /// block yields the address of the place `e` reaches: its value's var
    /// holds a pointer.
    fn headerPoints(self: *Emitter, e: Sexp) bool {
        const v = self.varOf(e, .header_value) orelse return false;
        return v.by == .pointer;
    }

    /// The address of the place a construct's subject `e` reaches, which
    /// its header's block yields (`headerPoints`), in a block that ends
    /// the header's temporaries: `(label: { slots break :label &place; })`.
    /// What the construct binds is the place's own, through the pointer:
    /// writable when the construct `writes` it.
    fn emitSubjectPtr(self: *Emitter, e: Sexp, writes: bool) Error!void {
        const h = try self.openHeaderBy(e, .pointer);
        switch ((try self.answers(e)).hands) {
            .place => {
                const saved = self.read_place;
                defer self.read_place = saved;
                self.read_place = !writes;
                const saved_subject = self.subject_path;
                defer self.subject_path = saved_subject;
                self.subject_path = e;
                try self.emitAddressOf(e);
            },
            // A view held as a pointer is the address it holds.
            .view => try self.emitWriteViewPtr(e),
            // A value that branches over views is the view its branch
            // yields; over places, the address of the leaf it takes.
            .branches => if (self.isPtrViewExpr(e)) try self.emitWriteViewPtr(e) else try self.emitLeafPtr(e, self.typeOf(e) orelse return self.unsupported(e, "an untyped header")),
            else => return self.unsupported(e, "a header that points at no place"),
        }
        try self.closeHeader(h);
    }

    fn emitStmtOnly(self: *Emitter, sexp: Sexp) Error!void {
        self.stmt = sexp;
        if (self.facts.node(.testCheckOf, sexp)) |report| return self.emitTestCheck(sexp, report);
        const head = sexp.kind() orelse {
            try self.w.writeAll("_ = ");
            try self.emitExpr(sexp);
            try self.w.writeAll(";");
            return;
        };
        switch (head) {
            .set => {
                const nest = self_check and self.nest_younger and self.isYounger(ir.Set.target(sexp));
                if (nest) try self.w.writeAll("{ ");
                try self.emitSet(sexp);
                if (nest) try self.w.writeAll(" }");
                try self.rawAssigned(sexp);
            },
            .destructure => try self.emitDestructure(sexp),
            .drop => try self.emitDrop(sexp),
            // An empty block: a statement wherever Zig wants one.
            .pass => try self.w.writeAll("{}"),
            // `rarely`: the function it starts is cold (`rig.cold`), and
            // any other block it starts unlikely (`rig.unlikely`).
            .rarely => try self.w.writeAll(if (self.fun.rarely == .list and self.fun.rarely.list.id == sexp.list.id) rt(.cold) ++ "();" else rt(.unlikely) ++ "();"),
            .@"return" => try self.emitReturn(sexp),
            .@"break" => try self.emitBreak(sexp),
            .@"continue" => try self.emitContinue(sexp),
            .panic => {
                try self.emitPanic(sexp);
                try self.w.writeAll(";");
            },
            .@"if" => try self.emitIf(sexp),
            .@"while", .@"for" => try self.emitLoop(sexp, "", null),
            .labeled => try self.emitLabeled(sexp),
            .match => try self.emitMatch(sexp, false, null),
            .block => try self.emitBlock(sexp),
            // `raw` marks an audit boundary for sema; it lowers to a block,
            // inside one whose `defer` checks the text it wrote (`openRaw`).
            .raw_block => {
                const saved = self.raw_frame;
                defer self.raw_frame = saved;
                const body = ir.RawBlock.body(sexp);
                const open = try self.openRaw(sexp, body, "");
                self.raw_depth += 1;
                defer self.raw_depth -= 1;
                try self.emitBlock(body);
                if (!open) return;
                const stmts = try self.stmtsOf(body);
                if (stmts.len == 0 or !isTerminatingStmt(stmts[stmts.len - 1])) try self.w.print(" {s} = .ran;", .{self.raw_frame.?.state});
                try self.w.writeAll(" }");
            },
            .@"defer", .@"errdefer" => {
                try self.w.print("{s} ", .{@tagName(head)});
                const body = ir.get(sexp, .body);
                if (body.isKind(.block)) {
                    try self.emitBlock(body);
                } else if (body.isKind(.destructure)) {
                    // Several results are bound in several Zig statements.
                    try self.w.writeAll("{ ");
                    try self.emitStmt(body);
                    try self.w.writeAll(" }");
                } else try self.emitStmt(body);
            },
            else => {
                if (try self.discardsValue(sexp)) try self.w.writeAll("_ = ");
                try self.emitExpr(sexp);
                try self.w.writeAll(";");
            },
        }
    }

    /// True when `expr` in statement position produces a value that Zig
    /// requires to be used.
    fn discardsValue(self: *Emitter, expr: Sexp) Error!bool {
        var e = expr;
        while (e.isKind(.propagate)) e = ir.Propagate.value(e);
        if (!e.isKind(.call)) return true;
        if (self.facts.node(.isPrintCall, e) or self.facts.node(.stringCall, e) != null) return false;
        // A call lowered to a labeled block is an expression Zig will not
        // take as a statement.
        if (self.facts.node(.calleeOf, e).isKind(.lambda)) return true;
        if (self.lowered.?.holdsParts(e)) return true;
        return !self.yieldsNothing(e);
    }

    /// An expression of type `Void` or `noreturn`.
    fn yieldsNothing(self: *Emitter, e: Sexp) bool {
        const ty = self.typeOf(e) orelse return false;
        return switch (self.facts.types.get(ty)) {
            .void, .noreturn => true,
            else => false,
        };
    }

    // -------------------------------------------------------------------------
    // Bindings and assignment
    // -------------------------------------------------------------------------

    /// Whether `target` is a name an older one views (`older_views`).
    fn isYounger(self: *Emitter, target: Sexp) bool {
        if (target != .src) return false;
        const sym = self.facts.node(.symbolOf, target) orelse return false;
        for (self.facts.layout(.olderViews, .{})) |v| if (v.younger == sym) return true;
        return false;
    }

    /// `(set kind target type expr)`.
    fn emitSet(self: *Emitter, sexp: Sexp) Error!void {
        const kind = rig.bindingKindOf(ir.Set.op(sexp));
        const target = ir.Set.target(sexp);
        const expr = ir.Set.value(sexp);

        if (kind.operator()) |op| {
            // `i += c` known not to overflow (`provenOf`): `i` read once,
            // as `+=` reads it.
            const cond = if (op == .@"+" and target == .src) self.provenIf(sexp) else null;
            if (op == .@"+" and target == .src and (self.provenOf(sexp).no_overflow or (cond != null and cond.?.tests.no_overflow))) {
                try self.emitPlace(target);
                try self.w.writeAll(if (self.provenOf(sexp).no_overflow) " = " ++ rt(.addProven) ++ "(" else " = " ++ rt(.addIf) ++ "(");
                try self.emitPlace(target);
                try self.w.writeAll(", ");
                try self.emitBare(expr);
                if (!self.provenOf(sexp).no_overflow) try self.w.print(", {s}", .{cond.?.flag});
                return self.w.writeAll(");");
            }
            return self.emitCompound(sexp, op);
        }
        if (target != .src) {
            return switch (kind) {
                .default => self.emitPlaceAssign(sexp),
                else => self.unsupported(sexp, "this binding target"),
            };
        }
        if (std.mem.eql(u8, self.srcText(target), "_")) return self.emitDiscard(expr);
        // Sema decides whether the name declares a binding or
        // reassigns one.
        const sym = self.facts.node(.symbolOf, target) orelse return self.unsupported(target, "an unresolved binding");
        // A fill is built in the local, never on the stack first.
        const in_place = (try self.assignOf(sexp)).fills_in_place;
        if (self.facts.symbols.items[sym].decl_pos == target.src.pos) {
            if (in_place) return self.emitFillBind(target, sym, expr);
            // A fork's record is made in the slot of this frame its
            // storage fact names (`task_record`), then started there.
            if (self.taskInFrame(expr)) {
                const slot = try self.hiddenStorage(expr, .task_record, .owned, .next);
                try self.w.print("var {s} = ", .{slot});
                try self.emitTask(expr, (try self.callRecord(expr)).kind);
                try self.w.writeAll(";\n");
                try self.writeIndent(self.indent);
                const saved = self.task_slot;
                defer self.task_slot = saved;
                self.task_slot = .{ .call = expr, .name = slot };
                return self.emitBind(sexp, sym);
            }
            try self.emitBind(sexp, sym);
        } else {
            const local = self.localBySym(sym) orelse return self.unsupported(target, "an assignment to this name");
            if (in_place) {
                try self.w.writeAll("@memset(&");
                try self.writeLocalPlace(local);
                try self.w.writeAll(", ");
                try self.emitBare(ir.ArrayFill.value(expr));
                return self.w.writeAll(");");
            }
            try self.emitRebind(local.*, expr, sexp);
        }
    }

    /// `q, r = f()`: the call's results go into `__rig_res_N` (the
    /// `results` storage fact), then each target takes its own, left to
    /// right, as the binding `x = e` it is (`(set op x _ (result_part))`,
    /// whose value is `__rig_res_N[j]`); a result no target takes (`_`)
    /// is dropped at the statement's end, the last first.
    fn emitDestructure(self: *Emitter, node: Sexp) Error!void {
        const value = ir.Destructure.value(node);
        const targets = ir.Destructure.targets(node).items();
        const ty = self.typeOf(value) orelse return self.unsupported(value, "an untyped call");
        const parts = switch (self.facts.types.get(ty)) {
            .results => |r| r,
            else => return self.unsupported(value, "a destructure of one value"),
        };
        if (parts.len != targets.len) return self.unsupported(node, "a destructure of the wrong arity");
        const kinds = (try self.needVar(node, .results)).parts;
        if (kinds.len != targets.len) return self.unsupported(node, "a destructure of results the plan did not part");
        var drops = false;
        for (targets, kinds) |t, k| if (!t.isKind(.set) and k != null) {
            drops = true;
        };
        const name = try self.hiddenStorage(node, .results, .owned, .next);
        try self.w.print("{s} {s} = ", .{ if (drops) "var" else "const", name });
        try self.emitBare(value);
        try self.w.writeAll(";");
        const saved = self.part_name;
        defer self.part_name = saved;
        var taken = false;
        for (targets, 0..) |t, j| {
            if (!t.isKind(.set)) continue;
            taken = true;
            self.part_name = try self.fmt("{s}[{d}]", .{ name, j });
            try self.w.writeAll("\n");
            try self.writeIndent(self.indent);
            try self.emitSet(t);
            try self.rawAssigned(t);
        }
        var j = targets.len;
        while (j > 0) {
            j -= 1;
            if (targets[j].isKind(.set)) continue;
            const kind = kinds[j] orelse continue;
            try self.w.writeAll(" ");
            try self.writeDrop(try self.fmt("{s}[{d}]", .{ name, j }), kind);
            try self.w.writeAll(";");
        }
        // Results no target takes, which own nothing.
        if (!taken and !drops) try self.w.print(" _ = {s};", .{name});
    }

    /// `_ = expr`, and a statement `<e` of anything but a name, which
    /// drops what it takes.
    fn emitDiscard(self: *Emitter, expr: Sexp) Error!void {
        // A discarded resource is dropped at once, and so is what a
        // method gives through a type parameter, whose type each
        // instance decides.
        if (self.facts.node(.isTypeParamCall, expr) or try self.dropOf(expr, .discard) != null) {
            try self.w.writeAll(rt(.discard) ++ "(");
            try self.emitBare(expr);
            return self.w.writeAll(");");
        }
        // A named place is discarded by address: it may be used
        // elsewhere, and Zig rejects discarding a used name. (A clone,
        // or a move the checker did not record as a take, of a value
        // that owns nothing is a copy; a take empties its place.)
        var place = expr;
        const takes = place.isKind(.move) and self.facts.node(.takes, place);
        if (!takes and (place.isKind(.read) or place.isKind(.write) or place.isKind(.clone) or place.isKind(.move))) place = ir.get(place, .operand);
        if ((try self.hasStorage(place)) and !place.isKind(.index)) {
            try self.w.writeAll("_ = &");
            try self.emitPlace(place);
            return self.w.writeAll(";");
        }
        try self.w.writeAll("_ = ");
        try self.emitBare(expr);
        try self.w.writeAll(";");
    }

    /// A new local array a fill builds in place (`lower.fillsInPlace`):
    /// `var a: [n]T = undefined; @memset(&a, x);`. The element is
    /// evaluated before the name is visible, so a shadow reads the old
    /// binding.
    fn emitFillBind(self: *Emitter, name_node: Sexp, sym: SymbolId, fill: Sexp) Error!void {
        const ty = self.symType(sym) orelse return self.unsupported(name_node, "an untyped binding");
        var value_buf: Writer.Allocating = .init(self.arena.allocator());
        {
            const saved_w = self.w;
            self.w = &value_buf.writer;
            defer self.w = saved_w;
            try self.emitBare(ir.ArrayFill.value(fill));
        }
        const stored = try self.declare(.{ .sym = sym, .ty = ty }, self.srcText(name_node));
        try self.w.print("var {s}: ", .{stored.zig_name});
        try self.emitTypeTy(ty);
        try self.w.print(" = undefined; @memset(&{s}, {s});", .{ stored.zig_name, value_buf.written() });
    }

    /// A new binding, declared by assignment `set`.
    fn emitBind(self: *Emitter, set: Sexp, sym: SymbolId) Error!void {
        const name_node = ir.Set.target(set);
        const type_node = ir.Set.type(set);
        const expr = ir.Set.value(set);
        if (expr.isKind(.lambda)) return self.emitClosureBinding(name_node, sym, expr);

        const s = self.facts.symbols.items[sym];
        const ty = self.symType(sym);
        // The address of a viewed place, a view held as a pointer, or the
        // value (`lower.bindHold`).
        const hold = try self.need((try self.assignOf(set)).hold, set);
        const is_view = hold == .view;
        const holds_ptr = hold != .value;
        var local: Local = .{ .sym = sym, .ty = ty, .is_ptr = holds_ptr };
        if (!holds_ptr) local.kind = self.holdOf(sym);
        if (local.kind != null) local.guard = self.resourceGuard(sym);

        const needs_ptr_self = local.kind == .value or local.kind == .optional;
        // Assigning a write view writes through it, leaving the
        // pointer as it is.
        const rebound = s.flags.repointed or s.flags.rebound;
        // A constant initializer would make a Zig `const` compile-time
        // known, and Zig would then evaluate later arithmetic on it at
        // compile time; Rig treats it as a run-time value, unless the
        // binding is a compile-time constant (`comptime_known`), whose
        // arithmetic is read through `rig.rt` (`rt_names`).
        // So would the address of a constant's part, which Zig reads
        // through at compile time (`row = ?grid[1]` of a module constant):
        // the view is held in a `var`, a run-time pointer.
        const is_var = rebound or (!holds_ptr and (s.flags.written or needs_ptr_self or
            (!s.flags.comptime_known and (isZigComptimeIn(self, expr, 0) or self.facts.isConstInt(sym))))) or
            (is_view and expr.isKind(.read) and isZigComptimeIn(self, ir.Read.operand(expr), 0));

        // Evaluate the value before the new name is visible, so a shadow
        // (`new x = x + 1`) reads the old binding.
        var value_buf: Writer.Allocating = .init(self.arena.allocator());
        {
            const saved_w = self.w;
            self.w = &value_buf.writer;
            defer self.w = saved_w;
            if (is_view) {
                try self.emitViewAddress(expr);
            } else if (holds_ptr) {
                try self.emitWriteViewPtr(expr);
            } else try self.emitBareAs(expr, ty);
        }

        const stored = try self.declare(local, self.srcText(name_node));
        try self.w.print("{s} {s}", .{ if (is_var) "var" else "const", stored.zig_name });
        if (holds_ptr) {
            // A rebindable view needs its pointer type spelled out.
            if (is_var and ty != null) {
                try self.w.writeAll(": ");
                try self.emitPointerTy(ty.?);
            }
        } else {
            if (ty != null and (type_node != .nil or self.isPlainTy(ty.?) or self.isEnumTy(ty.?) or self.isPlainTy(self.peelViews(ty.?)))) {
                // Literal and branch values need a runtime type, and so
                // does a bare variant of an enum with payloads, and a
                // view held by value of a plain value (`?(oi ?? 0)`).
                try self.w.writeAll(": ");
                try self.emitTypeTy(ty.?);
            }
        }
        try self.w.print(" = {s};", .{value_buf.written()});

        if (stored.guard != .none) {
            try self.w.writeAll("\n");
            try self.writeIndent(self.indent);
            try self.emitGuard(stored);
        } else if (is_var) {
            // Zig rejects a `var` it never sees mutated. A reassignment
            // is emitted as one; any other reason for `var` (a write
            // through the binding, which may land behind a pointer
            // field, run-time arithmetic, a `*Self` method) needs the
            // discard.
            if (!rebound) try self.w.print(" _ = &{s};", .{stored.zig_name});
        } else if (self.facts.isConstInt(sym) or self.facts.isCtLocal(sym)) {
            // A constant's uses may all be folded away, and an alias of a
            // compile-time parameter may be named only in types, which
            // name the parameter.
            try self.w.print(" _ = &{s};", .{stored.zig_name});
        }
    }

    /// Reassign an existing binding. A resource's old value is dropped
    /// after the new one has been computed (so `a = +a` works), and the
    /// guard is re-armed.
    fn emitRebind(self: *Emitter, local: Local, value: Sexp, set: Sexp) Error!void {
        const writes_through = self.facts.node(.writesThrough, set);
        if (local.is_ptr and !writes_through) {
            // A view local is rebound to view something else.
            try self.w.print("{s} = ", .{local.zig_name});
            if (value.isKind(.read) or value.isKind(.write)) try self.emitViewAddress(value) else try self.emitWriteViewPtr(value);
            return self.w.writeAll(";");
        }
        if (local.is_ptr) {
            // Through a `!T` parameter: the caller's value is replaced.
            const pointee = if (local.ty) |t| self.facts.layout(.writtenThrough, t) else null;
            if (pointee != null and self.isPtrViewTy(pointee.?)) {
                // A `!T` whose `T` is a view: the view it reaches is
                // pointed at another place, made first where the value
                // can act (`storesAfterValue`).
                if (self.varOf(value, .new_value) != null) {
                    const name = try self.hiddenStorage(value, .new_value, .owned, .{ .id = self.nextId() });
                    try self.w.print("{{ const {s} = ", .{name});
                    try self.emitWriteViewPtr(value);
                    try self.w.writeAll("; ");
                    try self.writeLocalPlace(&local);
                    return self.w.print(" = {s}; }}", .{name});
                }
                try self.writeLocalPlace(&local);
                try self.w.writeAll(" = ");
                try self.emitWriteViewPtr(value);
                return self.w.writeAll(";");
            }
            if (((try self.assignOf(set)).order).drops_old) {
                const new = try self.openNewValue(pointee, value);
                return self.w.print("; " ++ rt(.drop) ++ "({s}); {s}.* = {s}; }}", .{ local.zig_name, local.zig_name, new.name });
            }
        }
        const kind = local.kind orelse {
            // The value is made first when it can act, so the store goes
            // through the place as the value left it (`storesAfterValue`).
            const first = self.varOf(value, .new_value) != null;
            if (first) {
                const id = self.nextId();
                const name = try self.hiddenStorage(value, .new_value, .owned, .{ .id = id });
                try self.w.print("{{ const {s}", .{name});
                if (local.ty) |t| {
                    try self.w.writeAll(": ");
                    try self.emitTypeTy(if (local.is_ptr) self.facts.layout(.writtenThrough, t) else t);
                }
                try self.w.writeAll(" = ");
                try self.emitBareAs(value, local.ty);
                try self.w.writeAll("; ");
                try self.writeLocalPlace(&local);
                return self.w.print(" = {s}; }}", .{name});
            }
            try self.writeLocalPlace(&local);
            try self.w.writeAll(" = ");
            try self.emitBareAs(value, local.ty);
            try self.w.writeAll(";");
            return;
        };
        const new = try self.openNewValue(local.ty, value);
        try self.w.writeAll("; ");
        if (local.guard == .flag) try self.w.print("if ({s}) ", .{local.flag});
        try self.writeLocalDrop(&local, kind);
        try self.w.print("; {s} = {s};", .{ local.zig_name, new.name });
        if (local.guard == .flag) try self.w.print(" {s} = true;", .{local.flag});
        for (local.part_flags) |f| try self.w.print(" {s} = true;", .{f});
        try self.w.writeAll(" }");
    }

    /// A new value an assignment stores, `__rig_new_N`, its `N`, and the
    /// flag that guards its drop if a later step leaves (`SetOrder.guard`).
    const NewValue = struct { id: u32, name: []const u8, flag: []const u8 = "" };

    /// `{ const __rig_new_N: T = value`: a new value, computed before the
    /// one it replaces is dropped. The type lets a context-typed value
    /// (`List()`, `.variant(...)`) resolve.
    fn openNewValue(self: *Emitter, ty: ?TypeId, value: Sexp) Error!NewValue {
        const id = self.nextId();
        const name = try self.hiddenStorage(value, .new_value, .owned, .{ .id = id });
        try self.w.print("{{ const {s}", .{name});
        if (ty) |t| {
            try self.w.writeAll(": ");
            try self.emitTypeTy(t);
        }
        try self.w.writeAll(" = ");
        try self.emitBare(value);
        return .{ .id = id, .name = name };
    }

    /// `{ __rig_new_N: T = value;`, the value of assignment `set` made in
    /// its turn, before its target's steps. When a later step can leave
    /// (`SetOrder.guard`), the value is dropped on the way out unless the
    /// store takes it, clearing the flag: `var __rig_new_N: T = value;
    /// var __rig_live_N_new = true; defer if (__rig_live_N_new) rig.drop(&__rig_new_N);`.
    fn openSetValue(self: *Emitter, set: Sexp, ty: ?TypeId, how: AssignValue) Error!NewValue {
        const value = ir.Set.value(set);
        const order = (try self.assignOf(set)).order;
        const id = self.nextId();
        const name = try self.hiddenStorage(value, .new_value, .owned, .{ .id = id });
        const kind: ?ResourceKind = if (order.guard) try self.dropOf(value, .new_value) else null;
        if (order.guard and kind == null) return self.unsupported(value, "a guarded assignment value that owns nothing");
        try self.w.print("{{ {s} {s}", .{ if (kind == .value or kind == .optional) "var" else "const", name });
        if (ty) |t| {
            try self.w.writeAll(": ");
            try self.emitTypeTy(t);
        }
        try self.w.writeAll(" = ");
        if (how == .view) try self.emitWriteViewPtr(value) else try self.emitBare(value);
        try self.w.writeAll("; ");
        const k = kind orelse return .{ .id = id, .name = name };
        const flag = try self.fmt("__rig_live_{d}_new", .{id});
        try self.w.print("var {s} = true; defer if ({s}) ", .{ flag, flag });
        try self.writeDrop(name, k);
        try self.w.writeAll("; ");
        return .{ .id = id, .name = name, .flag = flag };
    }

    /// The new value as the store takes it: through its flag when a
    /// later step could have left (`openSetValue`).
    fn writeNewValue(self: *Emitter, new: NewValue) Error!void {
        if (new.flag.len > 0) return self.w.print(rt(.take) ++ "(&{s}, {s})", .{ new.flag, new.name });
        try self.w.writeAll(new.name);
    }

    /// Assignment to a field or element. When the place may hold a
    /// resource, the old value is dropped after the new one is computed.
    /// The steps run in the order of `SetOrder` (`openAssign`).
    fn emitPlaceAssign(self: *Emitter, set: Sexp) Error!void {
        const target = ir.Set.target(set);
        const value = ir.Set.value(set);
        // A target assigned through, a call's write view, writes the
        // value the view reaches (`emitTarget`).
        const through = facts.syntax.assignedThrough(target);
        const place_ty = if (through) (if (self.typeOf(target)) |t| self.facts.layout(.writtenThrough, t) else null) else self.typeOf(target);
        if (target.isKind(.index)) if (self.typeOf(ir.Index.object(target))) |t| if (self.isCellListTy(t)) {
            const order = try self.openAssign(set, self.typeOf(target), .value);
            try self.emitCellPtr(ir.Index.object(target));
            try self.w.writeAll(".listSet(");
            try self.emitBare(ir.Index.index(target));
            try self.w.writeAll(", ");
            try self.emitBare(value);
            try self.w.writeAll(");");
            return self.closeAssign(order);
        };
        const holds_view = if (through) (if (place_ty) |t| self.isPtrViewTy(t) else false) else (target != .src and self.isPtrViewExpr(target));
        if (holds_view) {
            // A field or element holding a view, or a view a call's write
            // view reaches, is pointed at another place.
            const order = try self.openAssign(set, null, .view);
            // An element is reached as the slot it is.
            if (through) try self.emitTarget(target) else if (target.isKind(.index)) try self.emitIndex(target, true) else try self.emitWriteViewPtr(target);
            try self.w.writeAll(" = ");
            try self.emitWriteViewPtr(value);
            try self.w.writeAll(";");
            return self.closeAssign(order);
        }
        const may_own = ((try self.assignOf(set)).order).drops_old;
        if (!may_own) {
            const order = try self.openAssign(set, place_ty, .value);
            try self.emitTarget(target);
            try self.w.writeAll(" = ");
            try self.emitBareAs(value, place_ty);
            try self.w.writeAll(";");
            // A field moved out at or below the target is held again.
            if (try self.partsOf(target)) |at| for (at.local.parts, at.local.part_flags) |p, f| if (partUnder(p, at.path) != null) {
                try self.w.print(" {s} = true;", .{f});
            };
            return self.closeAssign(order);
        }
        const new = try self.openSetValue(set, place_ty, .value);
        const first = self.hoisted.items.len;
        if (((try self.assignOf(set)).order).held) try self.hoistTarget(set, new.id);
        const slot = try self.hiddenStorage(target, .slot, .pointer, .{ .id = new.id });
        try self.w.print("const {s} = &", .{slot});
        try self.emitTarget(target);
        self.hoisted.shrinkRetainingCapacity(first);
        // A field moved out, or one holding fields moved out, drops only
        // what is still held, and holds all of the new value after.
        if (try self.partsOf(target)) |at| if (self.partsBelow(at.local, at.path)) {
            try self.w.print("; " ++ rt(.dropParts) ++ "({s}, ", .{slot});
            try self.writeParts(at.local, at.path);
            try self.w.print("); {s}.* = ", .{slot});
            try self.writeNewValue(new);
            try self.w.writeAll(";");
            for (at.local.parts, at.local.part_flags) |p, f| if (partUnder(p, at.path) != null) {
                try self.w.print(" {s} = true;", .{f});
            };
            return self.w.writeAll(" }");
        };
        // A field known to hold `none` there drops nothing.
        if (self.facts.node(.oldIsNone, set)) try self.w.print("; {s}.* = ", .{slot}) else try self.w.print("; " ++ rt(.drop) ++ "({s}); {s}.* = ", .{ slot, slot });
        try self.writeNewValue(new);
        try self.w.writeAll("; }");
    }

    /// How `openAssign` evaluates an assignment's value: as a value, or
    /// as the view a view-holding place is pointed at.
    const AssignValue = enum { value, view };

    /// Every assignment evaluates its value first, then its target from
    /// the base of its path outward, and only then finds the place and
    /// stores (SPEC §4), which is the order the ownership checker walks
    /// it in (`lower.eachSetStep`): a call in the value that grows,
    /// replaces, or frees what the target lies in cannot leave the store
    /// pointing into freed memory, and a call in the target cannot change
    /// what the value reads. When a step can act (`SetOrder.held`), this
    /// opens a block and evaluates the value into `__rig_new_N`, the base
    /// into `__rig_base_N` (`SetOrder.base`), and each index into
    /// `__rig_ix_N_k`, each in its turn and unless it is pure; the store
    /// written next names them. Returns what `closeAssign` needs, or null
    /// when nothing can act and the order is unobservable.
    fn openAssign(self: *Emitter, set: Sexp, ty: ?TypeId, how: AssignValue) Error!?usize {
        if (!((try self.assignOf(set)).order).held) return null;
        const first = self.hoisted.items.len;
        const value = ir.Set.value(set);
        var id: u32 = undefined;
        if (self.varOf(value, .new_value) == null) {
            id = self.nextId();
            try self.w.writeAll("{ ");
        } else {
            const new = try self.openSetValue(set, ty, how);
            id = new.id;
            try self.hoisted.append(self.allocator, .{ .node = value, .name = new.name, .flag = new.flag, .lifted = true });
        }
        try self.hoistTarget(set, id);
        return first;
    }

    fn closeAssign(self: *Emitter, order: ?usize) Error!void {
        const first = order orelse return;
        self.hoisted.shrinkRetainingCapacity(first);
        try self.w.writeAll(" }");
    }

    /// Evaluate the steps of assignment `set`'s target that it holds, in
    /// their turn (`lower.eachTargetStep`): its base into
    /// `__rig_base_<id>` when `SetOrder.base`, then each index that is not
    /// pure into `__rig_ix_<id>_<k>`, from the base outward.
    fn hoistTarget(self: *Emitter, set: Sexp, id: u32) Error!void {
        const Steps = struct {
            e: *Emitter,
            id: u32,
            base: bool,

            pub fn step(st: @This(), s: facts.SetStep) Error!void {
                switch (s.role) {
                    .value => {},
                    .base => if (st.base) try st.e.hoistBase(s.node, st.id),
                    .index => try st.e.hoistIndex(s.node, st.id),
                }
            }
        };
        const order = (try self.assignOf(set)).order;
        try facts.syntax.eachTargetStep(ir.Set.target(set), Steps{ .e = self, .id = id, .base = order.base });
    }

    /// `const __rig_base_<id> = base;`: the view the target's path starts
    /// from, as the path would reach it where the place is found, the
    /// pointer a write view is or the slice.
    fn hoistBase(self: *Emitter, base: Sexp, id: u32) Error!void {
        const name = try self.hiddenStorage(base, .base, .pointer, .{ .id = id });
        try self.w.print("const {s} = ", .{name});
        const saved = self.place_chain;
        defer self.place_chain = saved;
        self.place_chain = false;
        if (self.isPtrViewExpr(base)) try self.emitWriteViewPtr(base) else try self.emitBare(base);
        try self.w.writeAll("; ");
        try self.hoisted.append(self.allocator, .{ .node = base, .name = name });
    }

    fn hoistIndex(self: *Emitter, index: Sexp, id: u32) Error!void {
        if (self.varOf(index, .index) == null) return;
        const name = try self.hiddenStorage(index, .index, .owned, .{ .pair = .{ id, @intCast(self.hoisted.items.len) } });
        try self.w.print("const {s}", .{name});
        // An index is a number, read through a view of one.
        if (self.typeOf(index)) |t| {
            try self.w.writeAll(": ");
            try self.emitTypeTy(self.peelViews(t));
        }
        try self.w.writeAll(" = ");
        const saved = self.place_chain;
        defer self.place_chain = saved;
        self.place_chain = false;
        try self.emitBare(index);
        try self.w.writeAll("; ");
        try self.hoisted.append(self.allocator, .{ .node = index, .name = name });
    }

    /// Whether `ty` is a vector, or a view of one.
    fn isSimd(self: *Emitter, ty: ?TypeId) bool {
        const t = ty orelse return false;
        return self.facts.types.get(self.peelViews(t)) == .simd;
    }

    /// Whether `ty` is a mask, `Simd[Bool, n]`, or a view of one: a
    /// `rig.Mask(n)`, whose operators are the runtime's (`rig.maskOr`).
    fn isMask(self: *Emitter, ty: ?TypeId) bool {
        const t = ty orelse return false;
        return switch (self.facts.types.get(self.peelViews(t))) {
            .simd => |v| v.elem == self.facts.types.bool_id,
            else => false,
        };
    }

    /// The runtime function of a mask operator, or null for one that no mask takes.
    fn maskOperator(op: Tag) ?[]const u8 {
        return switch (op) {
            .@"&" => rt(.maskAnd) ++ "(",
            .@"|" => rt(.maskOr) ++ "(",
            .@"^" => rt(.maskXor) ++ "(",
            .@"==" => rt(.maskEq) ++ "(",
            .@"!=" => rt(.maskNe) ++ "(",
            else => null,
        };
    }

    /// The runtime function that shifts a vector's lanes by one amount
    /// (`<<`, `<<%`, or `>>`).
    fn vecShift(op: Tag) []const u8 {
        return switch (op) {
            .@"<<" => rt(.vecShl),
            .@"<<%" => rt(.vecShlWrap),
            else => rt(.vecShr),
        };
    }

    /// `x op= e` on a name or place, with the place evaluated once, after
    /// `e` (`openAssign`). An operator that lowers to a call
    /// (`lower.compoundCall`: `@divTrunc` for integer `/`, `rig.rem`,
    /// `@shlExact`, a vector's lane shifts, saturating and checked lanes,
    /// and a mask's operators) assigns the call's result; the others use
    /// Zig's own compound assignment.
    fn emitCompound(self: *Emitter, set: Sexp, op: Tag) Error!void {
        const target = ir.Set.target(set);
        const value = ir.Set.value(set);
        const shift = op == .@"<<" or op == .@"<<%" or op == .@">>";
        const assigned = try self.assignOf(set);
        const call = assigned.compound;
        // A vector's lanes shift (`vecShift`) and saturate through the
        // runtime, which takes the amount as it is.
        const lanes = call == .lane_shift;
        const builtin: ?[]const u8 = if (call) |c| switch (c) {
            .mask => switch (op) {
                .@"&" => rt(.maskAnd),
                .@"|" => rt(.maskOr),
                else => rt(.maskXor),
            },
            .lane_shift => vecShift(op),
            .lane_saturate => if (op == .@"+|") rt(.vecAddSat) else rt(.vecSubSat),
            .rem => rt(.rem),
            .div => "@divTrunc",
            .div_generic => rt(.div),
            .shl => "@shlExact",
            .lane_checked => laneHelper(op, assigned.lane_checked),
        } else null;
        // The value of a shift is its amount, of any integer type.
        const value_ty = self.typeOf(if (shift) value else target);
        const order = try self.openAssign(set, if (value_ty) |t| self.peelViews(t) else null, .value);
        // The value is an operand of the operator, so a constant in it is
        // a run-time value, as in `x op e` (`rt_names`): Zig would check a
        // shift amount it knows when it compiles.
        const saved_rt = self.rt_names;
        defer self.rt_names = saved_rt;
        self.rt_names = true;
        if (builtin) |b| {
            var slot: []const u8 = "";
            if (target == .src) {
                try self.emitTarget(target);
                try self.w.print(" = {s}(", .{b});
                try self.emitTarget(target);
            } else {
                slot = try self.hiddenStorage(target, .slot, .pointer, .next);
                try self.w.print("{{ const {s} = &", .{slot});
                try self.emitTarget(target);
                try self.w.print("; {s}.* = {s}({s}.*", .{ slot, b, slot });
            }
            try self.w.writeAll(", ");
            if (shift and !lanes) try self.emitShiftAmount(self.typeOf(target), value) else try self.emitBare(value);
            try self.w.writeAll(if (target == .src) ");" else "); }");
            return self.closeAssign(order);
        }
        try self.emitTarget(target);
        try self.w.print(" {s}= ", .{if (op == .@"<<%") "<<" else @tagName(op)});
        if (shift) try self.emitShiftAmount(self.typeOf(target), value) else try self.emitBare(value);
        try self.w.writeAll(";");
        return self.closeAssign(order);
    }

    /// What an assignment's target writes: a binding, field, or element
    /// (`emitPlace`), or, for a target assigned through
    /// (`assignedThrough`), the value the call's write view reaches: the
    /// pointer the base was held in (`hoistBase`), or the call, read
    /// through.
    fn emitTarget(self: *Emitter, target: Sexp) Error!void {
        if (!facts.syntax.assignedThrough(target)) return self.emitPlace(target);
        if (self.hoistedOf(target)) |h| return self.w.print("{s}.*", .{h.name});
        try self.w.writeAll("(");
        try self.emitWriteViewPtr(target);
        try self.w.writeAll(").*");
    }

    /// An assignable place: a binding, field, or element.
    fn emitPlace(self: *Emitter, target: Sexp) Error!void {
        if (target == .src) if (self.localOf(target)) |local| {
            if (self.subjectView(target, local)) |inner| return self.writeSubjectView(inner, local.zig_name);
            return self.writeLocalPlace(local);
        };
        if (target.isKind(.index)) {
            // An element holding a write view denotes the viewed
            // value, as a field holding one does (`emitValue`).
            if (self.onSubjectPath(target)) if (self.genericReadViewOf(target)) |inner| {
                try self.writeViewedPtrOpen(inner);
                try self.emitIndex(target, true);
                return self.w.writeAll(").*");
            };
            try self.emitIndex(target, true);
            if (self.isPtrViewExpr(target)) try self.w.writeAll(".*");
            return;
        }
        // A field of an element (`v[i].x = ...`) is reached through the
        // element's slot.
        const saved = self.place_chain;
        defer self.place_chain = saved;
        self.place_chain = true;
        try self.emitExpr(target);
    }

    /// The `T` of the generic read view `local` holds when `name` names it
    /// on the path of the `match` subject being emitted (`onSubjectPath`).
    fn subjectView(self: *Emitter, name: Sexp, local: *const Local) ?TypeId {
        if (!local.is_ptr or !self.onSubjectPath(name)) return null;
        return self.genericReadView(local.ty orelse return null);
    }

    fn writeSubjectView(self: *Emitter, inner: TypeId, zig_name: []const u8) Error!void {
        try self.writeViewedPtrOpen(inner);
        try self.w.print("{s}).*", .{zig_name});
    }

    fn writeLocalPlace(self: *Emitter, local: *const Local) Error!void {
        if (local.is_ptr) if (self.genericReadView(local.ty orelse return self.w.writeAll(local.zig_name))) |inner| {
            try self.writeViewedOpen(inner);
            try self.w.writeAll(local.zig_name);
            return self.w.writeAll(")");
        };
        try self.w.writeAll(local.zig_name);
        if (local.is_ptr) try self.w.writeAll(".*");
    }

    /// `<x` as a statement: drop now. `<e` of anything but a name drops
    /// what it takes, as `_ = <e` does.
    fn emitDrop(self: *Emitter, sexp: Sexp) Error!void {
        const target = ir.Drop.target(sexp);
        // `<p.f` of a field a use may move out: dropped now, its flag
        // cleared.
        if (try self.partsOf(target)) |at| for (at.local.parts, at.local.part_flags) |p, f| {
            if (!std.mem.eql(u8, p, at.path)) continue;
            try self.w.print("{s} = false; " ++ rt(.drop) ++ "(&", .{f});
            try self.emitPlace(target);
            return self.w.writeAll(");");
        };
        if (target != .src) return self.emitDiscard(target);
        const local = self.localOf(target) orelse return self.unsupported(sexp, "this drop");
        if (local.kind) |kind| {
            if (local.guard == .flag) try self.w.print("{s} = false; ", .{local.flag});
            try self.writeDrop(local.zig_name, kind);
            try self.w.writeAll(";");
            return;
        }
        // Ending a view or dropping plain data has no runtime effect;
        // the discard is the binding's use in Zig.
        try self.w.print("_ = &{s};", .{local.zig_name});
    }

    // -------------------------------------------------------------------------
    // Control flow
    // -------------------------------------------------------------------------

    /// The target being emitted that jump `node` goes to (`JumpDest`).
    fn jumpTarget(self: *Emitter, node: Sexp) Error!struct { dest: facts.JumpDest, target: *JumpTarget } {
        const dest = try self.need(self.facts.jumpDest(node), node);
        var i = self.targets.items.len;
        while (i > 0) {
            i -= 1;
            const t = &self.targets.items[i];
            if (sameNode(t.node, dest.target)) return .{ .dest = dest, .target = t };
        }
        return self.unsupported(node, "a jump to a construct that is not being emitted");
    }

    /// A fresh Zig label `__rig_<kind>_N`.
    fn newLabel(self: *Emitter, kind: []const u8) Error!*ZigLabel {
        const l = try self.arena.allocator().create(ZigLabel);
        l.* = .{ .name = try self.fmt("__rig_{s}_{d}", .{ kind, self.nextId() }) };
        return l;
    }

    /// The Zig label of a construct the program labels `$name:`: the name
    /// itself, unless a construct around it has it too (Zig rejects a
    /// label inside another of the same name).
    fn rigLabel(self: *Emitter, name: []const u8, kind: []const u8) Error!*ZigLabel {
        for (self.targets.items) |t| if (std.mem.eql(u8, t.rig_label, name)) return self.newLabel(kind);
        const l = try self.arena.allocator().create(ZigLabel);
        l.* = .{ .name = try self.fmt("{f}", .{ident(name)}) };
        return l;
    }

    /// The name of label `l`, which a jump is being written to.
    fn jumpTo(l: *ZigLabel) []const u8 {
        l.used = true;
        return l.name;
    }

    /// Write what follows into a buffer until `closeLabeled`, which puts
    /// `label: ` before it when a jump was written to the label.
    fn openLabeled(self: *Emitter, label: *ZigLabel) Error!Labeled {
        const buf = try self.arena.allocator().create(Writer.Allocating);
        buf.* = .init(self.arena.allocator());
        const l: Labeled = .{ .label = label, .saved = self.w, .buf = buf };
        self.w = &buf.writer;
        return l;
    }

    fn closeLabeled(self: *Emitter, l: Labeled) Error!void {
        self.w = l.saved;
        if (l.label.used) try self.w.print("{s}: ", .{l.label.name});
        try self.w.writeAll(l.buf.written());
    }

    /// `(return value?)`.
    fn emitReturn(self: *Emitter, node: Sexp) Error!void {
        const value = ir.Return.value(node);
        const leaves = try self.leaveRaw(self.rawLeft(), value);
        if (value == .nil) return self.w.writeAll(if (leaves) "return; }" else "return;");
        if (value.isKind(.results)) {
            try self.emitReturnResults(value);
            return if (leaves) self.w.writeAll(" }");
        }
        // A return that may fail is a site of a failure's trace.
        if (self.typeOf(value)) |t| if (self.facts.layout(.isErrorValue, t) or self.facts.types.get(t) == .fallible) try self.markSite(node);
        try self.w.writeAll("return ");
        try self.emitReturnValue(value);
        try self.w.writeAll(if (leaves) "; }" else ";");
    }

    /// The outermost `raw` block that a `return` here leaves.
    fn rawLeft(self: *Emitter) ?RawFrame {
        const f = self.raw_frame orelse return null;
        return if (f.closures == self.closure_depth) f else null;
    }

    /// `{ state = .left; `, before a jump with `value` (or `_`) that leaves
    /// the `raw` block `frame`, whose `}` the caller writes; false, and
    /// nothing, when the block checks no place or the jump may be a
    /// failure (`rawFails`).
    fn leaveRaw(self: *Emitter, frame: ?RawFrame, value: Sexp) Error!bool {
        const f = frame orelse return false;
        if (f.state.len == 0 or self.rawFails(value)) return false;
        try self.w.print("{{ {s} = .left; ", .{f.state});
        return true;
    }

    /// Whether making `value`, or the value itself, may be a failure,
    /// after which the text a `raw` block wrote may be unfinished.
    fn rawFails(self: *Emitter, value: Sexp) bool {
        if (contains(value, &.{ .propagate, .propagate_none })) return true;
        const ty = self.typeOf(value) orelse return false;
        return self.facts.types.get(ty) == .fallible or self.facts.layout(.isErrorValue, ty);
    }

    /// `rig.rawText(T, `, before `value`, which leaves the `raw` block
    /// `frame` as a `T`, when it is text a debug build checks; the caller
    /// closes it (`closeRawText`, with the same `value`).
    fn openRawText(self: *Emitter, frame: ?RawFrame, value: Sexp, ty: ?TypeId) Error!bool {
        if (frame == null) return false;
        const to = ty orelse return false;
        if (!self.isRawText(to) or !self.isRawText(self.typeOf(value) orelse return false)) return false;
        try self.w.writeAll(rt(.rawText) ++ "(");
        try self.emitTypeTy(to);
        try self.w.writeAll(", ");
        return true;
    }

    /// A String the block was given and gives back, `t` or `<t`, is read
    /// from where the block began to write it, as its place is.
    fn closeRawText(self: *Emitter, frame: ?RawFrame, value: Sexp, open: bool) Error!void {
        if (!open) return;
        const place = self.rawPlaceOf(frame, moved(value));
        try self.w.print(", {s}, \"{f}\")", .{ if (place) |p| p.from else "0", std.zig.fmtString(frame.?.at) });
    }

    /// The checked place of the `raw` block `frame` that `e` names.
    fn rawPlaceOf(self: *Emitter, frame: ?RawFrame, e: Sexp) ?RawPlace {
        const f = frame orelse return null;
        for (f.places) |p| if (self.samePlace(p.node, e)) return p;
        return null;
    }

    /// ` from = 0;`, after an assignment in a `raw` block, of each text it
    /// replaced: all of that is the block's. A String taken from a place
    /// (`rawTaken`) brings its own, ` from = from_there;`.
    fn rawAssigned(self: *Emitter, set: Sexp) Error!void {
        const f = self.rawLeft() orelse return;
        const target = ir.Set.target(set);
        const taken = if (rawTaken(ir.Set.value(set))) |t| self.rawPlaceOf(f, t) else null;
        for (f.places) |p| {
            var at = p.node;
            while (!self.samePlace(at, target)) at = if (at.isKind(.member)) ir.Member.object(at) else break;
            if (!self.samePlace(at, target)) continue;
            const whole = taken == null or !self.samePlace(p.node, target);
            try self.w.print(" {s} = {s};", .{ p.from, if (whole) "0" else taken.?.from });
        }
        // Left empty, it holds nothing of before.
        if (taken) |t| try self.w.print(" {s} = 0;", .{t.from});
    }

    /// Where `node` starts, as `file.rig:L:C`.
    fn shownPlace(self: *Emitter, node: Sexp) Error![]const u8 {
        return self.shownPos(self.facts.node(.startOf, node));
    }

    /// Position `pos` of this module, as `file.rig:L:C`.
    fn shownPos(self: *Emitter, pos: u32) Error![]const u8 {
        const at = self.file.locate(pos);
        const lc = diag.lineCol(at.text, pos - at.start);
        return self.fmt("{s}:{d}:{d}", .{ at.path, lc.line, lc.col });
    }

    /// Whether a value of type `ty` that leaves `raw` is text: a String, a
    /// `?String`, or a `Static`, or an optional or fallible one.
    fn isRawText(self: *Emitter, ty: TypeId) bool {
        const t = self.unwrapOptionals(self.peelViews(self.unwrapOptionals(self.unwrapFallible(ty))));
        return t == self.facts.types.string_id or switch (self.facts.types.get(t)) {
            .string_view, .static => true,
            else => false,
        };
    }

    /// Enters the `raw` block `node`. The outermost one of a function
    /// sets `raw_frame`, and, when it writes text that is sure to live
    /// past it (`rawPlaces`), opens a Zig block, named `label` unless that
    /// is "", whose `defer` checks that text in a debug build:
    ///
    ///     { var state: rig.RawExit = .failed; var n = rig.rawTextEnd(&t);
    ///       defer if (rig.raw_text_checked) { if (state == .ran) rig.rawTextAt(&t, n, "f.rig:3:3"); };
    ///
    /// `n` is where the text the block wrote starts: its end as the block
    /// began, lowered by a `truncate` or `clear` (`rig.rawCut`) and by an
    /// assignment (`rawAssigned`). So the check costs what the block wrote,
    /// however long the text is. A place the block moves out has one too,
    /// which the String it was moved into takes over.
    ///
    /// The caller marks `state` as the body ends, and each jump out does
    /// (`leaveRaw`); a failure leaves it `.failed`, which checks nothing.
    /// A function's own text is checked only where the body ends, since a
    /// jump may be about to drop it; text a `!T` parameter reaches, at a
    /// jump too. True when it opened one, which the caller closes.
    fn openRaw(self: *Emitter, node: Sexp, body: Sexp, label: []const u8) Error!bool {
        if (self.raw_depth > 0) return false;
        self.raw_frame = .{ .at = try self.shownPlace(node), .closures = self.closure_depth, .targets = self.targets.items.len };
        const places = try self.rawPlaces(body);
        if (places.len == 0) return false;
        const id = self.nextId();
        const state = try self.fmt("__rig_raw_{d}", .{id});
        self.raw_frame.?.state = state;
        if (label.len > 0) try self.w.print("{s}: ", .{label});
        // A block every exit of which fails never sets it.
        try self.w.print("{{ var {s}: " ++ rt(.RawExit) ++ " = .failed; _ = &{s}; ", .{ state, state });
        for (places, 0..) |*p, i| {
            p.from = try self.fmt("{s}_{d}", .{ state, i });
            try self.w.print("var {s}: usize = ", .{p.from});
            if (p.address.len == 0) {
                try self.w.print("0; _ = &{s}; ", .{p.from});
                continue;
            }
            if (p.alive.len > 0) try self.w.print("if ({s}) ", .{p.alive});
            try self.w.print(rt(.rawTextEnd) ++ "({s}){s}; _ = &{s}; ", .{ p.address, if (p.alive.len > 0) " else 0" else "", p.from });
        }
        self.raw_frame.?.places = places;
        try self.w.writeAll("defer if (" ++ rt(.raw_text_checked) ++ ") {");
        for (places) |p| {
            if (!p.read) continue;
            try self.w.print(" if ({s} {s}", .{ state, if (p.param) "!= .failed" else "== .ran" });
            if (p.alive.len > 0) try self.w.print(" and {s}", .{p.alive});
            try self.w.print(") " ++ rt(.rawTextAt) ++ "({s}, {s}, \"{f}\");", .{ p.address, p.from, std.zig.fmtString(self.raw_frame.?.at) });
        }
        try self.w.writeAll(" }; ");
        return true;
    }

    /// The text places the `raw` block `body` assigns, writes by a
    /// String's own methods, or takes: a local String (a `String?`, a
    /// `Static`) or a field path of a local object, or the same through a
    /// `!T` parameter. One is there to read when the block ends however it
    /// ran (`read`) when the block neither moves it, drops it, nor gives a
    /// write view of it. An element, a view, and text in a handle or an
    /// optional are none, since reading them again could run code, fail,
    /// or read what was freed.
    fn rawPlaces(self: *Emitter, body: Sexp) Error![]RawPlace {
        var nodes: std.ArrayList(Sexp) = .empty;
        try self.rawWrites(body, &nodes);
        const a = self.arena.allocator();
        const stmts = try self.stmtsOf(body);
        if (stmts.len > 0) try nodes.append(a, stmts[stmts.len - 1]);
        var out: std.ArrayList(RawPlace) = .empty;
        for (nodes.items) |p| {
            for (out.items) |q| {
                if (self.samePlace(p, q.node)) break;
            } else if (try self.rawPlace(body, p)) |place| try out.append(a, place);
        }
        return out.items;
    }

    /// The places of text the `raw` block's `e` writes or takes, or that
    /// may be one: the targets of its assignments, the Strings whose own
    /// methods it calls through a write view, and what it moves or returns.
    fn rawWrites(self: *Emitter, e: Sexp, out: *std.ArrayList(Sexp)) Error!void {
        if (e != .list or e.isKind(.lambda)) return;
        const place: ?Sexp = if (e.kind()) |k| switch (k) {
            .set => ir.Set.target(e),
            .move => ir.Move.operand(e),
            .@"return" => ir.Return.value(e),
            .@"break" => ir.Break.value(e),
            else => self.rawMethodSelf(e),
        } else null;
        if (place) |p| try out.append(self.arena.allocator(), p);
        for (e.items()) |c| try self.rawWrites(c, out);
    }

    /// `t` of `!t.push(b)` and the String's other methods that write it.
    fn rawMethodSelf(self: *Emitter, call: Sexp) ?Sexp {
        const self_place = writtenSelf(call) orelse return null;
        if (self.facts.node(.stringCall, call) != null) return self_place;
        // `append_rune`, the one such method written in std.
        const ty = self.typeOf(self_place) orelse return null;
        const name = self.srcText(ir.Member.name(calledMember(call).?));
        return if (self.peelViews(ty) == self.facts.types.string_id and std.mem.eql(u8, name, "append_rune")) self_place else null;
    }

    fn rawPlace(self: *Emitter, body: Sexp, p: Sexp) Error!?RawPlace {
        const types = self.facts.types;
        // A field path of a local, each object on it held by value.
        var root = p;
        while (root.isKind(.member)) {
            root = ir.Member.object(root);
            const ty = self.typeOf(root) orelse return null;
            const obj = if (root == .src) self.peelViews(ty) else ty;
            switch (types.get(obj)) {
                .nominal => {},
                .parameterized_nominal => |pn| if (self.facts.layout(.owns, pn.sym) and self.facts.isBuiltinGeneric(pn.sym.sym)) return null,
                else => return null,
            }
        }
        if (root != .src) return null;
        const local = self.localOf(root) orelse {
            // A local of the block, of use when it takes another's text.
            if (p != .src or self.typeOf(p) != types.string_id or !self.rawTakes(body, p)) return null;
            return .{ .node = p, .address = "", .alive = "", .param = false, .read = false };
        };
        const root_ty = local.ty orelse return null;
        const param = types.get(root_ty) == .write_view;
        const ty = self.typeOf(p) orelse return null;
        const leaf = self.unwrapOptionals(if (p == .src and param) self.peelViews(ty) else ty);
        const static = types.get(leaf) == .static;
        if (leaf != types.string_id and !static) return null;
        const sym = self.facts.symbols.items[local.sym];
        if (param) {
            if (sym.kind != .param or !local.is_ptr or sym.flags.repointed) return null;
        } else {
            if (local.is_ptr or sym.kind == .capture) return null;
            if (local.guard == .none and !(static and p == .src)) return null;
        }
        // A field a use may move out is there behind its flag.
        var alive = consumeFlag(local) orelse "";
        if (try self.partsOf(p)) |at| for (local.parts, local.part_flags) |part, flag| {
            if (!std.mem.eql(u8, part, at.path)) {
                if (partUnder(part, at.path) != null or partUnder(at.path, part) != null) return null;
            } else alive = if (alive.len > 0) try self.fmt("{s} and {s}", .{ alive, flag }) else flag;
        };
        const read = self.rawKeeps(body, p, local.sym, param);

        var buf: Writer.Allocating = .init(self.arena.allocator());
        const saved = self.w;
        self.w = &buf.writer;
        defer self.w = saved;
        try self.emitAddressOf(p);
        // A field reached by a call is not read again.
        const address = buf.written();
        if (std.mem.indexOfAny(u8, address, "([{") != null) return null;
        return .{ .node = p, .address = address, .alive = alive, .param = param, .read = read };
    }

    /// Whether the `raw` block's `e` binds or assigns the local `p` a
    /// String it takes.
    fn rawTakes(self: *Emitter, e: Sexp, p: Sexp) bool {
        if (e != .list or e.isKind(.lambda)) return false;
        if (e.isKind(.set) and rawTaken(ir.Set.value(e)) != null and self.samePlace(ir.Set.target(e), p)) return true;
        for (e.items()) |c| if (self.rawTakes(c, p)) return true;
        return false;
    }

    /// Whether `e`, in a `raw` block, leaves `place`, a field path of the
    /// local `sym`, its value and no other holder of a write view of it:
    /// it neither moves nor drops any of it, a closure does not name it,
    /// and `!sym...` is only the self of a String's own method, or of a
    /// call that keeps nothing (it gives plain data, and takes no other
    /// write view to keep one in), or of another field's (`apart`). A
    /// `!T` parameter (`param`) is also never named alone, which passes
    /// the view on. A local a `return` moves out is not read there, so
    /// that leaves it.
    fn rawKeeps(self: *Emitter, e: Sexp, place: Sexp, sym: SymbolId, param: bool) bool {
        if (e == .src) return !param or self.facts.node(.symbolOf, e) != sym;
        if (e != .list) return true;
        switch (e.kind() orelse return self.rawKeepsAll(e, place, sym, param)) {
            .lambda => return !self.namesSym(e, sym),
            .@"return" => {
                const value = ir.Return.value(e);
                if (!param and value.isKind(.move) and self.rootedAt(ir.Move.operand(value), sym)) return true;
            },
            .move, .drop, .write => |k| {
                const operand = switch (k) {
                    .move => ir.Move.operand(e),
                    .drop => ir.Drop.target(e),
                    else => ir.Write.operand(e),
                };
                if (self.rootedAt(operand, sym)) return self.apart(operand, place) and self.rawKeepsPath(operand, place, sym, param);
            },
            // A field or an element read; only an index can do more.
            .member => if (self.rootedAt(e, sym)) return self.rawKeepsPath(e, place, sym, param),
            .index => if (self.rootedAt(e, sym)) return self.rawKeepsPath(e, place, sym, param),
            .read => if (self.rootedAt(e, sym)) return self.rawKeepsPath(e, place, sym, param),
            .set => {
                const target = ir.Set.target(e);
                if (self.rootedAt(target, sym)) {
                    return self.rawKeepsPath(target, place, sym, param) and self.rawKeeps(ir.Set.value(e), place, sym, param);
                }
            },
            .call => if (writtenSelf(e)) |self_place| if (self.rootedAt(self_place, sym)) {
                if (self.rawMethodSelf(e) == null and !self.apart(self_place, place)) {
                    if (self.typeOf(e)) |t| if (t != self.facts.types.void_id) switch (self.facts.types.get(t)) {
                        .int, .float, .bool => {},
                        else => return false,
                    };
                    for (ir.Call.args(e)) |x| if (contains(x, &.{.write})) return false;
                    if (ir.get(e, .task) != .nil) return false;
                }
                if (!self.rawKeepsPath(self_place, place, sym, param)) return false;
                for (ir.Call.args(e)) |x| if (!self.rawKeeps(x, place, sym, param)) return false;
                return true;
            },
            else => {},
        }
        return self.rawKeepsAll(e, place, sym, param);
    }

    fn rawKeepsAll(self: *Emitter, e: Sexp, place: Sexp, sym: SymbolId, param: bool) bool {
        for (e.items()) |c| if (!self.rawKeeps(c, place, sym, param)) return false;
        return true;
    }

    /// `rawKeeps` of the indexes on the path `e` from `sym`.
    fn rawKeepsPath(self: *Emitter, e: Sexp, place: Sexp, sym: SymbolId, param: bool) bool {
        var x = e;
        while (x != .src) {
            if (x.isKind(.index) and !self.rawKeeps(ir.Index.index(x), place, sym, param)) return false;
            x = pathBase(x).?;
        }
        return true;
    }

    /// Whether the places `a` and `b`, of one local, are in different
    /// fields of it, so that a write of one leaves the other.
    fn apart(self: *Emitter, a: Sexp, b: Sexp) bool {
        if (a == .src or b == .src) return false;
        if (self.apart(pathBase(a).?, b) or self.apart(a, pathBase(b).?)) return true;
        return a.isKind(.member) and b.isKind(.member) and self.samePlace(ir.Member.object(a), ir.Member.object(b)) and
            !std.mem.eql(u8, self.srcText(ir.Member.name(a)), self.srcText(ir.Member.name(b)));
    }

    fn rootedAt(self: *Emitter, e: Sexp, sym: SymbolId) bool {
        var x = e;
        while (x != .src) x = pathBase(x) orelse return false;
        return self.facts.node(.symbolOf, x) == sym;
    }

    /// Whether a leaf of `e` names `sym`.
    fn namesSym(self: *Emitter, e: Sexp, sym: SymbolId) bool {
        if (e == .src) return self.facts.node(.symbolOf, e) == sym;
        if (e != .list) return false;
        for (e.items()) |c| if (self.namesSym(c, sym)) return true;
        return false;
    }

    /// Whether `a` and `b` are the same field path of one local.
    fn samePlace(self: *Emitter, a: Sexp, b: Sexp) bool {
        if (a == .src and b == .src) {
            const sym = self.facts.node(.symbolOf, a) orelse return false;
            return sym == self.facts.node(.symbolOf, b);
        }
        return a.isKind(.member) and b.isKind(.member) and
            std.mem.eql(u8, self.srcText(ir.Member.name(a)), self.srcText(ir.Member.name(b))) and
            self.samePlace(ir.Member.object(a), ir.Member.object(b));
    }

    /// A value leaving the function. Resource bindings reached in tail
    /// position (directly, or through `if`/`match` branches) are moved
    /// out, so their scope-exit drop is disarmed.
    fn emitReturnValue(self: *Emitter, value: Sexp) Error!void {
        return self.emitResultValue(value, self.fun.return_ty);
    }

    /// `return a, b`: `return .{ a, b }`, each part a result of its type
    /// in its position, as `return x` gives `x` (`emitResultValue`).
    fn emitReturnResults(self: *Emitter, value: Sexp) Error!void {
        const ret = self.fun.return_ty orelse return self.unsupported(value, "several results from a function that gives one");
        const tys = self.facts.layout(.resultsOf, ret) orelse return self.unsupported(value, "several results from a function that gives one");
        const parts = ir.Results.values(value);
        if ((try self.answers(value)).hoists_results) return self.emitHoistedResults(value, parts, tys);
        try self.w.writeAll("return .{ ");
        for (parts, tys, 0..) |p, ty, i| {
            if (i > 0) try self.w.writeAll(", ");
            try self.emitResultValue(p, ty);
        }
        try self.w.writeAll(" };");
    }

    /// `return a, b` whose later part can leave after an earlier one that
    /// owns (`lower.hoistsResults`): each part is made into
    /// `__rig_arg_N_i` in its turn, an owned one dropped on the way out
    /// unless the return takes it.
    fn emitHoistedResults(self: *Emitter, value: Sexp, parts: []const Sexp, tys: []const TypeId) Error!void {
        const id = self.nextId();
        const names = try self.arena.allocator().alloc([]const u8, parts.len);
        const flags = try self.arena.allocator().alloc(?[]const u8, parts.len);
        const kinds = (try self.needVar(value, .argument)).parts;
        if (kinds.len != parts.len) return self.unsupported(value, "results of another arity than the function's");
        try self.openBrace();
        for (parts, tys, kinds, names, flags, 0..) |p, ty, kind, *name, *flag, i| {
            name.* = try self.hiddenStorage(value, .argument, .owned, .{ .pair = .{ id, @intCast(i) } });
            try self.writeIndent(self.indent);
            try self.w.print("{s} {s}: ", .{ if (kind != null) "var" else "const", name.* });
            try self.emitTypeTy(ty);
            try self.w.writeAll(" = ");
            try self.emitResultValue(p, ty);
            try self.w.writeAll(";");
            flag.* = null;
            if (kind) |k| {
                const f = try self.fmt("__rig_live_{d}_{d}", .{ id, i });
                flag.* = f;
                try self.w.print(" var {s} = true; defer if ({s}) ", .{ f, f });
                try self.writeDrop(name.*, k);
                try self.w.writeAll(";");
            }
            try self.w.writeAll("\n");
        }
        try self.writeIndent(self.indent);
        try self.w.writeAll("return .{ ");
        for (names, flags, 0..) |name, flag, i| {
            if (i > 0) try self.w.writeAll(", ");
            if (flag) |f| try self.w.print(rt(.take) ++ "(&{s}, {s})", .{ f, name }) else try self.w.writeAll(name);
        }
        try self.w.writeAll(" };\n");
        try self.closeBrace();
    }

    /// `value` leaving the function as a result of type `result`.
    fn emitResultValue(self: *Emitter, value: Sexp, result: ?TypeId) Error!void {
        // A result that is a view held as a pointer, or an optional or a
        // fallible one, returns the pointer; an error value is itself.
        if (result) |r| if (self.isPtrViewTy(self.unwrapOptionals(self.unwrapFallible(r)))) {
            const error_value = if (self.typeOf(value)) |t| self.facts.layout(.isErrorValue, t) else false;
            if (!error_value) return self.emitWriteViewPtr(value);
        };
        // Text a `return` inside `raw` gives leaves the block.
        const frame = self.rawLeft();
        const text = try self.openRawText(frame, value, result);
        self.bare = true;
        try self.emitValue(value, true);
        try self.closeRawText(frame, value, text);
    }

    /// `(break value-or-_ label?)`: leaves the loop's result block, or
    /// the loop; a value leaves the block of the loop it gives a value to.
    fn emitBreak(self: *Emitter, node: Sexp) Error!void {
        const value = ir.Break.value(node);
        const jump = try self.jumpTarget(node);
        if (jump.dest.to != .exit) return self.unsupported(node, "a `break` that does not leave its target");
        const t = jump.target;
        const frame = self.rawJumped(t);
        const leaves = try self.leaveRaw(frame, value);
        if (value == .nil) return self.w.print("break :{s};{s}", .{ jumpTo(t.brk), if (leaves) " }" else "" });
        const ty = t.value_ty orelse return self.unsupported(node, "a `break` value outside a loop used as a value");
        try self.w.print("break :{s} ", .{jumpTo(t.brk)});
        const text = try self.openRawText(frame, value, ty);
        self.bare = true;
        try self.emitValueAs(value, ty);
        try self.closeRawText(frame, value, text);
        try self.w.writeAll(if (leaves) "; }" else ";");
    }

    /// `(continue label?)`: the Zig jump from the part of the loop being
    /// emitted (`JumpTarget.part`) that goes where the checkers sent it
    /// (`JumpDest.to`): from the condition, `continue :loop`, which runs
    /// a step that is the continue expression; from the body,
    /// `break :body`, which goes on to the step or the head; from the
    /// step, `break :step`, which ends it.
    fn emitContinue(self: *Emitter, node: Sexp) Error!void {
        const jump = try self.jumpTarget(node);
        const t = jump.target;
        const loop = t.loop orelse return self.unsupported(node, "a `continue` to a block");
        const has_step = t.step_point != null;
        const step_continues = if (t.step_point) |sp| sp == .continue_expr else false;
        const zig: struct { to: facts.JumpDest.To, word: []const u8, label: ?*ZigLabel } = switch (t.part) {
            .cond => .{ .to = if (step_continues) .step else .head, .word = "continue", .label = loop },
            .body => .{ .to = if (has_step) .step else .head, .word = "break", .label = t.body },
            .step => .{ .to = .head, .word = "break", .label = t.step },
        };
        if (zig.to != jump.dest.to) return self.unsupported(node, "a `continue` the checkers sent elsewhere");
        const label = zig.label orelse return self.unsupported(node, "a `continue` from a part with no block");
        const leaves = try self.leaveRaw(self.rawJumped(t), .nil);
        try self.w.print("{s} :{s};{s}", .{ zig.word, jumpTo(label), if (leaves) " }" else "" });
    }

    /// The outermost `raw` block that a jump to `t` leaves.
    fn rawJumped(self: *Emitter, t: *const JumpTarget) ?RawFrame {
        const f = self.rawLeft() orelse return null;
        const index = (@intFromPtr(t) - @intFromPtr(self.targets.items.ptr)) / @sizeOf(JumpTarget);
        return if (index < f.targets) f else null;
    }

    /// Statement `if`: `(if cond then else?)`.
    fn emitIf(self: *Emitter, sexp: Sexp) Error!void {
        const cond = ir.If.cond(sexp);
        if (try self.hasAsMatch(cond)) return self.emitIfChain(sexp);
        if (rig.isConditionJoin(cond)) return self.emitIfJoined(sexp);
        // A value the condition holds (`Header.held`) lives in a block
        // around the `if`.
        if (cond.isKind(.as) and self.facts.node(.headerOf, cond) == .held) {
            try self.openBrace();
            const mark = try self.emitHeld(cond);
            defer self.hoisted.shrinkRetainingCapacity(mark);
            try self.writeIndent(self.indent);
            try self.emitIfAs(sexp);
            try self.w.writeAll("\n");
            return self.closeBrace();
        }
        return self.emitIfAs(sexp);
    }

    /// `emitIf` once a held value is in place.
    fn emitIfAs(self: *Emitter, sexp: Sexp) Error!void {
        const cond = ir.If.cond(sexp);
        const else_ = ir.If.@"else"(sexp);
        try self.w.writeAll("if ");
        if (rig.isAsPart(cond)) {
            try self.pushScope();
            try self.emitBodyWith(ir.If.then(sexp), try self.emitCond(cond));
            try self.popScope();
        } else {
            _ = try self.emitCond(cond);
            try self.emitBranchStmt(ir.If.then(sexp));
        }
        if (else_ != .nil) {
            try self.w.writeAll(" else ");
            if (else_.isKind(.@"if")) try self.emitIf(else_) else try self.emitBranchStmt(else_);
        }
    }

    /// The parts of a binding condition (`rig.bindsInCondition`), in order.
    fn conditionParts(self: *Emitter, cond: Sexp) Error![]const Sexp {
        const Parts = struct {
            list: std.ArrayList(Sexp) = .empty,
            a: std.mem.Allocator,
            pub fn part(v: *@This(), p: Sexp) Error!void {
                try v.list.append(v.a, p);
            }
        };
        var parts: Parts = .{ .a = self.arena.allocator() };
        try facts.syntax.eachGuardPart(cond, &parts);
        return parts.list.items;
    }

    /// One nested `if` per part of a binding condition, each opening its
    /// block and binding its name (`emitCond`); `fail`, when given, is the
    /// `else` of each. The caller closes them with `closeParts`.
    fn openParts(self: *Emitter, parts: []const Sexp) Error!void {
        for (parts, 0..) |p, i| {
            if (i > 0) try self.writeIndent(self.indent);
            try self.w.writeAll("if ");
            const prelude = try self.emitCond(p);
            try self.openBrace();
            try self.emitPrelude(prelude);
        }
    }

    fn closeParts(self: *Emitter, n: usize, fail: ?[]const u8) Error!void {
        for (0..n) |i| {
            try self.closeBrace();
            if (fail) |f| try self.w.print(" else {s}", .{f});
            if (i + 1 < n) try self.w.writeAll("\n");
        }
    }

    /// Statement `if a as x and ...`: nested `if`s, one per part, sharing
    /// one `else`, which a flag cleared on the way into the body selects.
    ///
    ///     {
    ///         var __rig_else_N = true;
    ///         if (a) |x| { if (x > 0) { __rig_else_N = false; ... } }
    ///         if (__rig_else_N) { ... }
    ///     }
    fn emitIfJoined(self: *Emitter, sexp: Sexp) Error!void {
        const parts = try self.conditionParts(ir.If.cond(sexp));
        const else_ = ir.If.@"else"(sexp);
        try self.pushScope();
        var flag: ?[]const u8 = null;
        if (else_ != .nil) {
            flag = try self.fmt("__rig_else_{d}", .{self.nextId()});
            try self.openBrace();
            try self.line("var {s} = true;", .{flag.?});
            try self.writeIndent(self.indent);
        }
        try self.openParts(parts);
        if (flag) |f| try self.line("{s} = false;", .{f});
        try self.emitStmts(try self.stmtsOf(ir.If.then(sexp)));
        try self.closeParts(parts.len, null);
        try self.popScope();
        if (flag) |f| {
            try self.w.writeAll("\n");
            try self.writeIndent(self.indent);
            try self.w.print("if ({s}) ", .{f});
            if (else_.isKind(.@"if")) {
                try self.openBrace();
                try self.writeIndent(self.indent);
                try self.emitIf(else_);
                try self.w.writeAll("\n");
                try self.closeBrace();
            } else try self.emitBranchStmt(else_);
            try self.w.writeAll("\n");
            try self.closeBrace();
        }
    }

    /// Whether a condition has a part `s matches .circle(r)` (`as_match`),
    /// which `emitChain` writes.
    fn hasAsMatch(self: *Emitter, cond: Sexp) Error!bool {
        if (!rig.bindsInCondition(cond)) return false;
        for (try self.conditionParts(cond)) |p| if (p.isKind(.as_match)) return true;
        return false;
    }

    /// The parts of a condition from `parts[i]` on, each around the rest,
    /// and `end` inside the last: a Bool part is an `if`, an `as` part an
    /// `if` that binds (`emitCond`), and `s matches .circle(r)` the `match` it
    /// is (`rig.asMatchOf`), whose first arm goes on and whose other arm
    /// (`_`, dropping what `<s` took) does not. A part that fails runs
    /// `miss`, when given (`break` in a loop), and otherwise falls
    /// through, past the parts.
    /// `end.run(emitter)` writes what the innermost part goes on to.
    fn emitChain(self: *Emitter, parts: []const Sexp, i: usize, end: anytype, miss: ?[]const u8) Error!void {
        if (i == parts.len) return end.run(self);
        const p = parts[i];
        try self.writeIndent(self.indent);
        if (p.isKind(.as_match)) {
            const arms: ChainArms(@TypeOf(end)) = .{ .parts = parts, .i = i, .end = end, .miss = miss };
            try self.emitMatch(rig.asMatchOf(p), false, &arms);
            return self.w.writeAll("\n");
        }
        try self.w.writeAll("if ");
        const prelude = try self.emitCond(p);
        try self.openBrace();
        try self.emitPrelude(prelude);
        try self.emitChain(parts, i + 1, end, miss);
        try self.closeBrace();
        if (miss) |m| try self.w.print(" else {s};", .{m});
        try self.w.writeAll("\n");
    }

    /// The arms of the `match` a part `s matches .circle(r)` is, in a chain
    /// (`emitChain`): the first goes on with the parts after it, the other
    /// runs the chain's `miss`, or falls through.
    fn ChainArms(comptime End: type) type {
        return struct {
            parts: []const Sexp,
            i: usize,
            end: End,
            miss: ?[]const u8,

            fn arm(a: *const @This(), e: *Emitter, index: usize, prelude: Prelude) Error!void {
                try e.openBrace();
                try e.emitPrelude(prelude);
                if (index == 0) {
                    try e.emitChain(a.parts, a.i + 1, a.end, a.miss);
                } else if (a.miss) |m| try e.line("{s};", .{m});
                try e.closeBrace();
            }
        };
    }

    /// Statement `if` whose condition has a part `s matches .circle(r)`: the
    /// parts nested (`emitChain`), sharing one `else`, which a flag
    /// cleared on the way into the body selects, as `emitIfJoined` does.
    fn emitIfChain(self: *Emitter, sexp: Sexp) Error!void {
        const else_ = ir.If.@"else"(sexp);
        try self.openBrace();
        var flag: ?[]const u8 = null;
        if (else_ != .nil) {
            flag = try self.fmt("__rig_else_{d}", .{self.nextId()});
            try self.line("var {s} = true;", .{flag.?});
        }
        try self.pushScope();
        const End = struct {
            sexp: Sexp,
            flag: ?[]const u8,
            fn run(c: *const @This(), e: *Emitter) Error!void {
                if (c.flag) |f| try e.line("{s} = false;", .{f});
                try e.emitStmts(try e.stmtsOf(ir.If.then(c.sexp)));
            }
        };
        const end: End = .{ .sexp = sexp, .flag = flag };
        try self.emitChain(try self.conditionParts(ir.If.cond(sexp)), 0, &end, null);
        try self.popScope();
        if (flag) |f| {
            try self.writeIndent(self.indent);
            try self.w.print("if ({s}) ", .{f});
            if (else_.isKind(.@"if")) {
                try self.openBrace();
                try self.writeIndent(self.indent);
                try self.emitIf(else_);
                try self.w.writeAll("\n");
                try self.closeBrace();
            } else try self.emitBranchStmt(else_);
            try self.w.writeAll("\n");
        }
        try self.closeBrace();
    }

    /// `(cond) ` for `if`/`while`, or the head of `if expr as name`,
    /// whose prelude binds the name (`emitOptionalHead`).
    fn emitCond(self: *Emitter, cond: Sexp) Error!Prelude {
        if (cond.isKind(.as)) return self.emitOptionalHead(cond);
        if (cond.isKind(.as_results)) {
            return self.emitResultsHead(cond);
        }
        try self.w.writeAll("(");
        try self.emitHeader(cond);
        try self.w.writeAll(") ");
        return .{};
    }

    /// A statement-position body that starts with `prelude`.
    fn emitBodyWith(self: *Emitter, body: Sexp, prelude: Prelude) Error!void {
        try self.openBrace();
        try self.emitPrelude(prelude);
        try self.emitStmts(try self.stmtsOf(body));
        try self.closeBrace();
    }

    fn emitBranchStmt(self: *Emitter, branch: Sexp) Error!void {
        if (branch.isKind(.block)) return self.emitBlock(branch);
        try self.w.writeAll("{ ");
        try self.emitStmt(branch);
        try self.w.writeAll(" }");
    }

    /// `(labeled name stmt)`: a labeled loop, or a labeled `match`, `raw`
    /// block, or block, which `break $name` leaves as it leaves a Zig
    /// labeled block.
    fn emitLabeled(self: *Emitter, sexp: Sexp) Error!void {
        const stmt = ir.Labeled.stmt(sexp);
        const name = self.srcText(ir.Labeled.label(sexp));
        if (stmt.isKind(.@"while") or stmt.isKind(.@"for")) return self.emitLoop(stmt, name, null);
        const label = try self.rigLabel(name, "label");
        try self.targets.append(self.allocator, .{ .node = stmt, .rig_label = name, .brk = label, .part = .body });
        defer _ = self.targets.pop();
        const l = try self.openLabeled(label);
        try self.openBrace();
        try self.emitStmts(&.{stmt});
        try self.closeBrace();
        try self.closeLabeled(l);
    }

    /// A loop being emitted (`emitLoop`).
    const Loop = struct {
        /// The block around the loop, which holds what its header holds,
        /// and gives a `loop` used as a value its value.
        res: *ZigLabel,
        /// That block, once opened.
        outer: ?Labeled = null,
        /// The Zig loop.
        loop: *ZigLabel,
        /// The block of the body, which a `continue` leaves.
        body: *ZigLabel,
        target: JumpTarget,
        /// Its index in `targets`, once entered.
        index: usize = 0,
        /// The count of turns of the outermost loop it is in, or its own
        /// (`Emitter.yield_checks`), which it counts down as each turn
        /// ends and the next begins: in a Zig `while`, in its continue
        /// expression, so a turn that leaves the loop counts nothing;
        /// in Zig's own `for`, which has none, as each turn's body
        /// starts (`top_turn`).
        turns: ?[]const u8 = null,
        top_turn: bool = false,
    };

    /// `while` and every form of `for` (docs/internals/INTERNALS.md, "Loops"):
    ///
    ///     __rig_loop_N: {                  // when there is a value, or a held header
    ///         <the values the header holds>
    ///         L: while (true) : (step) {   // or Zig's own `for`, `while (it.next())`
    ///             <one `if` per condition part, each `else break`>
    ///             __rig_body_N: { body }   // `continue` is `break :__rig_body_N`
    ///             <a step that reads a binding of the condition>
    ///         }
    ///     }
    ///
    /// A `break` leaves the outer block when there is a value, and
    /// otherwise the loop. A label is written only where a jump goes to
    /// it (`openLabeled`).
    fn emitLoop(self: *Emitter, loop: Sexp, rig_label: []const u8, value: ?TypeId) Error!void {
        var lp: Loop = .{
            .res = try self.newLabel("loop"),
            .loop = if (rig_label.len > 0) try self.rigLabel(rig_label, "label") else try self.newLabel(if (loop.isKind(.@"while")) "while" else "for"),
            .body = try self.newLabel("body"),
            .target = undefined,
        };
        const has_res = value != null;
        lp.target = .{ .node = loop, .rig_label = rig_label, .brk = if (has_res) lp.res else lp.loop, .loop = lp.loop, .body = lp.body, .value_ty = value };
        if (has_res) try self.openLoopBlock(&lp);
        // Every loop counts its turns: an outermost loop keeps the count,
        // in the block around it, and the loops in it count it down too,
        // so an inner loop that runs long between the outer loop's turns
        // still reaches a yield check.
        const outer_turns = self.fun.turns;
        defer self.fun.turns = outer_turns;
        if (self.yield_checks) {
            if (self.fun.loops == 0 or outer_turns == null) {
                try self.openLoopBlock(&lp);
                lp.turns = try self.fmt("__rig_turns_{d}", .{self.nextId()});
                try self.line("var {s}: u32 = " ++ rt(.tick_turns) ++ ";", .{lp.turns.?});
                self.fun.turns = lp.turns;
            } else lp.turns = outer_turns;
        }
        self.fun.loops += 1;
        defer self.fun.loops -= 1;
        const depth = self.targets.items.len;
        if (loop.isKind(.@"while")) try self.emitWhile(loop, &lp) else try self.emitFor(loop, &lp);
        std.debug.assert(self.targets.items.len == depth + 1);
        _ = self.targets.pop();
        if (lp.outer) |o| {
            try self.w.writeAll("\n");
            try self.closeBrace();
            try self.closeLabeled(o);
        }
    }

    /// Open the block around loop `lp`, if it is not open yet.
    fn openLoopBlock(self: *Emitter, lp: *Loop) Error!void {
        if (lp.outer != null) return;
        lp.outer = try self.openLabeled(lp.res);
        try self.openBrace();
    }

    /// Where the Zig loop starts: on a line of its own in the block
    /// around it.
    fn startLoopLine(self: *Emitter, lp: *Loop) Error!void {
        if (lp.outer != null) try self.writeIndent(self.indent);
    }

    /// Make loop `lp` the target of the jumps that go to it, emitting its
    /// condition until its body opens.
    fn enterLoop(self: *Emitter, lp: *Loop) Error!void {
        lp.target.part = .cond;
        lp.index = self.targets.items.len;
        try self.targets.append(self.allocator, lp.target);
    }

    /// Open the body's block, which a `continue` leaves.
    fn openLoopBody(self: *Emitter, lp: *Loop) Error!Labeled {
        self.targets.items[lp.index].part = .body;
        const l = try self.openLabeled(lp.body);
        try self.openBrace();
        if (lp.turns) |n| if (lp.top_turn) try self.line(rt(.turn) ++ "(&{s});", .{n});
        return l;
    }

    /// The continue expression of loop `lp`'s Zig `while`: the loop's
    /// turn counted, then `step`, Zig statements (none, or one `x += 1`
    /// with no `;`, or several, each with its own).
    fn writeStep(self: *Emitter, lp: *const Loop, step: []const u8) Error!void {
        const one = std.mem.indexOfScalar(u8, step, ';') == null;
        if (lp.turns) |n| {
            if (step.len == 0) return self.w.print(": (" ++ rt(.turn) ++ "(&{s})) ", .{n});
            return self.w.print(": ({{ " ++ rt(.turn) ++ "(&{s}); {s}{s} }}) ", .{ n, step, if (one) ";" else "" });
        }
        if (step.len == 0) return;
        if (one) return self.w.print(": ({s}) ", .{step});
        try self.w.print(": ({{ {s} }}) ", .{step});
    }

    /// The body's statements and the end of its block.
    fn closeLoopBody(self: *Emitter, lp: *Loop, l: Labeled, body: Sexp) Error!void {
        try self.emitStmts(try self.stmtsOf(body));
        try self.closeBrace();
        try self.closeLabeled(l);
        self.targets.items[lp.index].part = .cond;
    }

    /// `(while cond step body else?)` (`emitLoop`): a `while (true)` with
    /// one `if` per part of the condition inside, each leaving the loop
    /// when it fails, then the body's block. A step that runs after the
    /// body (`StepPoint.after_body`) follows it in the bindings' scope;
    /// any other is the loop's continue expression, which runs after the
    /// bindings end, also after a `continue` in the condition.
    fn emitWhile(self: *Emitter, sexp: Sexp, lp: *Loop) Error!void {
        const cond = ir.While.cond(sexp);
        const step = ir.While.step(sexp);
        lp.target.step_point = if (step == .nil) null else (try self.stepOf(sexp)).loop.step_point;
        const step_inside = lp.target.step_point == .after_body;
        try self.startLoopLine(lp);
        try self.enterLoop(lp);
        const l = try self.openLabeled(lp.loop);
        try self.w.writeAll("while (true) ");
        if (step != .nil and !step_inside) {
            try self.w.writeAll(": (");
            if (lp.turns) |n| try self.w.print("{{ " ++ rt(.turn) ++ "(&{s}); ", .{n});
            try self.emitStep(step, lp);
            if (lp.turns != null) try self.w.writeAll(" }");
            try self.w.writeAll(") ");
        } else try self.writeStep(lp, "");
        try self.openBrace();
        // `loop` has no condition to fail.
        const always = cond == .src and std.mem.eql(u8, self.srcText(cond), "true");
        const parts: []const Sexp = if (always) &.{} else try self.conditionParts(cond);
        // A part `s matches .circle(r)` nests the rest in its `match`, and a
        // value it does not match leaves the loop (`emitChain`).
        if (!always and try self.hasAsMatch(cond)) {
            const End = struct {
                lp: *Loop,
                sexp: Sexp,
                step_inside: bool,
                fn run(c: *const @This(), e: *Emitter) Error!void {
                    try e.writeIndent(e.indent);
                    const body = try e.openLoopBody(c.lp);
                    try e.closeLoopBody(c.lp, body, ir.While.body(c.sexp));
                    try e.w.writeAll("\n");
                    if (c.step_inside) {
                        try e.writeIndent(e.indent);
                        try e.emitStep(ir.While.step(c.sexp), c.lp);
                        try e.w.writeAll("\n");
                    }
                }
            };
            const end: End = .{ .lp = lp, .sexp = sexp, .step_inside = step_inside };
            try self.emitChain(parts, 0, &end, "break");
            try self.closeBrace();
            return self.closeLabeled(l);
        }
        var opened: usize = 0;
        for (parts) |p| {
            try self.writeIndent(self.indent);
            if (rig.isAsPart(p)) {
                try self.w.writeAll("if ");
                const prelude = try self.emitCond(p);
                try self.openBrace();
                try self.emitPrelude(prelude);
                opened += 1;
            } else {
                try self.w.writeAll("if (!(");
                try self.emitHeader(p);
                try self.w.writeAll(")) break;\n");
            }
        }
        try self.writeIndent(self.indent);
        const body = try self.openLoopBody(lp);
        try self.closeLoopBody(lp, body, ir.While.body(sexp));
        try self.w.writeAll("\n");
        if (step != .nil and step_inside) {
            try self.writeIndent(self.indent);
            try self.emitStep(step, lp);
            try self.w.writeAll("\n");
        }
        for (0..opened) |_| {
            try self.closeBrace();
            try self.w.writeAll(" else break;\n");
        }
        try self.closeBrace();
        try self.closeLabeled(l);
    }

    /// The step of `while` loop `lp`: a statement, so an assignment drops
    /// the value it replaces, in a block a `continue` in it leaves, which
    /// ends the step.
    fn emitStep(self: *Emitter, step: Sexp, lp: *Loop) Error!void {
        const label = try self.newLabel("step");
        const t = &self.targets.items[lp.index];
        const saved = t.part;
        t.part = .step;
        t.step = label;
        defer {
            self.targets.items[lp.index].part = saved;
            self.targets.items[lp.index].step = null;
        }
        const l = try self.openLabeled(label);
        try self.w.writeAll("{ ");
        try self.emitStmt(step);
        try self.w.writeAll(" }");
        try self.closeLabeled(l);
    }

    /// Whether `node` reads `sym`: by name, or through a closure's
    /// capture of it (a capture's symbol is its own, whose `origin`,
    /// through captures of captures, is `sym`).
    fn usesSymbol(self: *Emitter, node: Sexp, sym: SymbolId) bool {
        if (node == .src) {
            var at = self.facts.node(.symbolOf, node) orelse return false;
            while (at != sym) {
                const s = self.facts.symbols.items[at];
                if (s.kind != .capture or s.origin == facts.symbol_invalid) return false;
                at = s.origin;
            }
            return true;
        }
        if (node != .list) return false;
        for (node.items()) |c| if (self.usesSymbol(c, sym)) return true;
        return false;
    }

    /// A loop used as a value: its block (`emitLoop`) gives it the value
    /// of the `break` that leaves it, or of its `else`.
    ///
    ///     @as(T, __rig_loop_N: {
    ///         for (xs) |x| { ... break :__rig_loop_N v; ... }
    ///         break :__rig_loop_N else_value;
    ///     })
    fn emitLoopValue(self: *Emitter, sexp: Sexp) Error!void {
        const labeled = sexp.isKind(.labeled);
        const loop = if (labeled) ir.Labeled.stmt(sexp) else sexp;
        const ty = self.typeOf(loop) orelse return self.unsupported(sexp, "an untyped loop value");
        self.stmt = sexp;
        try self.writeAsOpen(ty);
        try self.emitLoop(loop, if (labeled) self.srcText(ir.Labeled.label(sexp)) else "", ty);
        try self.w.writeAll(")");
    }

    /// The index binding of `for i, x in ...` when the body reads it.
    fn loopIndex(self: *Emitter, sexp: Sexp) ?SymbolId {
        const sym = self.facts.node(.symbolOf, ir.For.index(sexp)) orelse return null;
        return if (self.facts.layout(.isUsed, sym)) sym else null;
    }

    /// `const i: Int = @as(i64, @bitCast(@as(u64, counter)));` at the top of a
    /// loop body. The counter is an index below a length: a length is at
    /// most `maxInt(isize)` on a 64-bit target and below 2^32 on a 32-bit
    /// one, so it fits `u64` (a widening, the identity on 64-bit) and its
    /// bits read as `i64` are exact on every target, with no per-iteration
    /// check.
    fn bindLoopIndex(self: *Emitter, sexp: Sexp, counter: []const u8) Error!void {
        const sym = self.loopIndex(sexp) orelse return;
        const local = try self.declare(.{ .sym = sym, .ty = self.symType(sym) }, self.srcText(ir.For.index(sexp)));
        try self.line("const {s}: {s} = @as({s}, @bitCast(@as(u64, {s})));", .{ local.zig_name, int_zig, int_zig, counter });
    }

    /// `(for mode binding index-binding source body else?)` (`emitLoop`):
    /// Zig's own `for`, or a `while` over an iterator or a range, whose
    /// body's block binds the element. The source is evaluated before the
    /// loop is entered, so a jump in it targets the loop around this one.
    fn emitFor(self: *Emitter, sexp: Sexp, lp: *Loop) Error!void {
        const mode = ir.For.mode(sexp).tag;
        const binding = ir.For.@"var"(sexp);
        const source = ir.For.source(sexp);
        if (source.isKind(.@"..")) return self.emitRangeFor(sexp, lp);

        // A List or an array that a shared handle holds is walked where
        // the handle reaches it (`sema.loopWalks`, `writeReach`).
        const held_ty = self.typeOf(source);
        const walked = if (held_ty) |t| self.facts.layout(.loopWalks, t) else null;
        const through = walked != null and walked != self.peelViews(held_ty.?);
        const src_ty = if (through) walked else held_ty;
        const is_list = src_ty != null and (self.isListTy(src_ty.?) or self.facts.layout(.tableElem, self.peelViews(src_ty.?)) != null);
        // A List or an array of values that move, which the loop takes or
        // its source makes, hands its elements over one at a time, each
        // taken from its `iterator` var.
        if (self.varOf(sexp, .iterator) != null) return self.emitConsumingFor(sexp, lp, !is_list);
        if ((try self.stepOf(sexp)).each.fold) |how| return self.emitFold(sexp, lp, how, is_list);
        const elem_sym = self.facts.node(.symbolOf, binding);
        const elem_ty: ?TypeId = if (elem_sym) |s| self.symType(s) else null;
        const header = self.facts.node(.headerOf, sexp);
        // An array the loop takes is held in a `var`, and each element is
        // reached through a pointer into it, as the body's own.
        const owned = header == .taken;
        // A resource element is a view of its slot; an element that is
        // itself a read view is the view, copied.
        const elem_is_view = if (src_ty) |t| if (self.loopElem(t)) |e| e == elem_ty else false else false;
        // A binding that is the bytes of a String element walks the elements
        // by address and takes each one's bytes.
        const string_bytes = (try self.stepOf(sexp)).each.string_bytes;
        const by_ptr = mode == .write or owned or string_bytes or (try self.stepOf(sexp)).each.in_place or
            (elem_ty != null and self.facts.types.get(elem_ty.?) == .read_view and !elem_is_view);

        // A value the loop holds, or the array it takes, lives in the
        // block around it.
        var taken: []const u8 = "";
        var mark: ?usize = null;
        if (owned or header == .held) {
            try self.openLoopBlock(lp);
            if (header == .held) mark = try self.emitHeld(sexp);
            if (owned) {
                taken = try self.hiddenStorage(sexp, .taken, .owned, .next);
                try self.writeIndent(self.indent);
                try self.w.print("var {s} = ", .{taken});
                try self.emitHeader(source);
                try self.w.writeAll(";\n");
            }
        }
        defer if (mark) |m| self.hoisted.shrinkRetainingCapacity(m);
        try self.startLoopLine(lp);
        try self.pushScope();
        const l = try self.openLabeled(lp.loop);
        // Zig's `for` has no continue expression: each turn's body
        // counts it.
        lp.top_turn = true;
        try self.w.writeAll("for (");
        // Writing an array's elements in place iterates through a pointer.
        const array_ptr = by_ptr and !is_list and src_ty != null and self.facts.types.get(self.peelViews(src_ty.?)) == .array;
        if (through) {
            if (array_ptr) try self.w.writeAll("&");
            try self.emitMemberBase(source, held_ty);
            try self.writeReach(held_ty.?);
        } else if (owned) try self.w.print("&{s}", .{taken}) else if (self.headerPoints(source)) {
            // A place reached through temporaries is walked where it is.
            try self.emitSubjectPtr(source, mode == .write);
            if (!array_ptr) try self.w.writeAll(".*");
        } else if (array_ptr) try self.emitAddressOf(source) else {
            const h = try self.openHeader(source);
            try self.emitExpr(source);
            try self.closeHeader(h);
        }
        if (is_list) try self.w.writeAll(".items()");
        // `for b in ?t` walks the bytes of a String, boxed or not.
        if (src_ty) |t| if (self.stringReach(t)) |reach| try self.w.print("{s}.bytes()", .{reach});
        const counter = try self.fmt("__rig_i_{d}", .{self.nextId()});
        // An index nobody reads needs no counter.
        const indexed = self.loopIndex(sexp) != null;
        try self.w.writeAll(if (indexed) ", 0..) |" else ") |");
        var elem_name: []const u8 = "_";
        var bytes_of: []const u8 = "";
        var bytes_name: []const u8 = "";
        if (elem_sym) |s| if (self.facts.layout(.isUsed, s)) {
            const stored = try self.declare(.{ .sym = s, .ty = elem_ty, .is_ptr = by_ptr and !string_bytes }, self.srcText(binding));
            if (string_bytes) {
                bytes_of = try self.hiddenStorage(sexp, .element, .pointer, .next);
                bytes_name = stored.zig_name;
                elem_name = try self.fmt("*{s}", .{bytes_of});
            } else elem_name = try self.fmt("{s}{s}", .{ if (by_ptr) "*" else "", stored.zig_name });
        };
        try self.w.print("{s}{s}{s}| ", .{ elem_name, if (indexed) ", " else "", if (indexed) counter else "" });
        try self.enterLoop(lp);
        const body = try self.openLoopBody(lp);
        if (bytes_of.len > 0) try self.line("const {s} = {s}.bytes();", .{ bytes_name, bytes_of });
        try self.bindLoopIndex(sexp, counter);
        try self.closeLoopBody(lp, body, ir.For.body(sexp));
        try self.closeLabeled(l);
        try self.popScope();
    }

    /// A `for` that folds integers into a local (`lower.fold`): one
    /// call, which counts the loop's turns as the loop would.
    ///
    ///     s = rig.fold(.add, s, xs, &__rig_turns_N);
    fn emitFold(self: *Emitter, sexp: Sexp, lp: *Loop, how: facts.Fold, is_list: bool) Error!void {
        const source = ir.For.source(sexp);
        const set = (try self.stmtsOf(ir.For.body(sexp)))[0];
        const sum = self.facts.node(.symbolOf, ir.Set.target(set)) orelse return self.unsupported(set, "a fold into no name");
        const local = self.localBySym(sum) orelse return self.unsupported(set, "a fold into no local");
        try self.startLoopLine(lp);
        try self.writeLocalPlace(local);
        try self.w.print(" = " ++ rt(.fold) ++ "(.{s}, ", .{@tagName(how)});
        try self.writeLocalPlace(local);
        try self.w.writeAll(", ");
        if (self.headerPoints(source)) {
            try self.emitSubjectPtr(source, false);
            try self.w.writeAll(".*");
        } else {
            const h = try self.openHeader(source);
            try self.emitExpr(source);
            try self.closeHeader(h);
        }
        if (is_list) try self.w.writeAll(".items()");
        try self.enterLoop(lp);
        if (lp.turns) |n| try self.w.print(", &{s});", .{n}) else try self.w.writeAll(", null);");
    }

    /// `for x in <v`: the List (or the array, `array`) is consumed; each
    /// element is handed to `x`, which owns it for one iteration.
    /// Elements a `break` or `return` leaves behind are dropped with it.
    ///
    ///     { var it = v.intoIter(); defer it.deinit();
    ///       while (it.next()) |e| { var x = e; defer rig.drop(&x); ... } }
    fn emitConsumingFor(self: *Emitter, sexp: Sexp, lp: *Loop, array: bool) Error!void {
        const binding = ir.For.@"var"(sexp);
        const id = self.nextId();
        const it = try self.hiddenStorage(sexp, .iterator, .owned, .{ .id = id });
        const tmp = try self.hiddenStorage(sexp, .element, .owned, .{ .id = id });
        const counter = try self.fmt("__rig_i_{d}", .{id});
        const indexed = self.loopIndex(sexp) != null;

        try self.openLoopBlock(lp);
        try self.writeIndent(self.indent);
        try self.w.print("var {s} = {s}(", .{ it, if (array) rt(.arrayIntoIter) else "" });
        const h = try self.openHeader(ir.For.source(sexp));
        try self.emitMoved(ir.For.source(sexp));
        try self.closeHeader(h);
        try self.w.writeAll(if (array) ");\n" else ").intoIter();\n");
        try self.line("defer {s}.deinit();", .{it});
        if (indexed) try self.line("var {s}: usize = 0;", .{counter});
        try self.startLoopLine(lp);
        try self.enterLoop(lp);
        const l = try self.openLabeled(lp.loop);
        const elem = if (self.typeOf(ir.For.source(sexp))) |t| self.loopElem(t) else null;
        if (elem != null and self.routesPayload(elem.?)) {
            try self.w.print("while (" ++ rt(.some) ++ "({s}.next())) |{s}| ", .{ it, tmp });
        } else try self.w.print("while ({s}.next()) |{s}| ", .{ it, tmp });
        try self.writeStep(lp, if (indexed) try self.fmt("{s} += 1", .{counter}) else "");
        const body = try self.openLoopBody(lp);
        const sym = self.facts.node(.symbolOf, binding);
        const ty: ?TypeId = if (sym) |s| self.symType(s) else null;
        if (sym != null and self.holdOf(sym.?) != null) {
            try self.bindOptionalResource(.{ .cond = sexp, .name = binding, .tmp = tmp });
        } else if (sym != null and self.facts.layout(.isUsed, sym.?)) {
            const local = try self.declare(.{ .sym = sym.?, .ty = ty }, self.srcText(binding));
            try self.line("const {s} = {s};", .{ local.zig_name, tmp });
        } else {
            // No name owns the element (`for _ in <v`): it is dropped here.
            try self.line(rt(.discard) ++ "({s});", .{tmp});
        }
        try self.bindLoopIndex(sexp, counter);
        try self.closeLoopBody(lp, body, ir.For.body(sexp));
        try self.closeLabeled(l);
    }

    /// `for i in a..b`: a half-open integer range. `a..=b` includes its
    /// end, which may be the type's largest value, so its counter is
    /// stepped only while it is below the end, and a flag ends the loop.
    fn emitRangeFor(self: *Emitter, sexp: Sexp, lp: *Loop) Error!void {
        const binding = ir.For.@"var"(sexp);
        const range = ir.For.source(sexp);
        const id = self.nextId();
        const counter = try self.hiddenStorage(sexp, .range_start, .owned, .{ .id = id });
        const end = try self.hiddenStorage(sexp, .range_end, .owned, .{ .id = id });
        const sym = self.facts.node(.symbolOf, binding);
        // The counter and the element have the bounds' type, which the
        // checker records on the range (`checkFor`), named or `_`.
        const int_ty = self.facts.rangeElem(range) orelse return self.unsupported(range, "a range of no recorded type");

        try self.openLoopBlock(lp);
        for ([2][]const u8{ counter, end }, [2]Sexp{ ir.@"..".left(range), ir.@"..".right(range) }, [2][]const u8{ "var", "const" }) |name, bound, decl| {
            try self.writeIndent(self.indent);
            try self.w.print("{s} {s}: ", .{ decl, name });
            try self.emitTypeTy(int_ty);
            try self.w.writeAll(" = ");
            try self.emitHeader(bound);
            try self.w.writeAll(";\n");
        }
        const more = if (rig.isInclusive(range)) try self.hiddenStorage(sexp, .range_more, .owned, .{ .id = id }) else "";
        if (more.len > 0) try self.line("var {s} = {s} <= {s};", .{ more, counter, end });
        try self.startLoopLine(lp);
        try self.enterLoop(lp);
        const l = try self.openLabeled(lp.loop);
        if (more.len > 0) {
            try self.w.print("while ({s}) ", .{more});
            try self.writeStep(lp, try self.fmt("{s} = {s} < {s}; {s} +%= 1;", .{ more, counter, end, counter }));
        } else {
            try self.w.print("while ({s} < {s}) ", .{ counter, end });
            try self.writeStep(lp, try self.fmt("{s} += 1", .{counter}));
        }
        const body = try self.openLoopBody(lp);
        if (sym) |s| if (self.facts.layout(.isUsed, s)) {
            const stored = try self.declare(.{ .sym = s, .ty = int_ty }, self.srcText(binding));
            try self.line("const {s} = {s};", .{ stored.zig_name, counter });
        };
        try self.closeLoopBody(lp, body, ir.For.body(sexp));
        try self.closeLabeled(l);
    }

    // -------------------------------------------------------------------------
    // Match
    // -------------------------------------------------------------------------

    /// How a match reaches its subject (`facts.MatchMode`).
    const MatchMode = facts.MatchMode;

    /// What `emitMatch` knows about a match's subject.
    const MatchInfo = struct {
        match: Sexp,
        mode: MatchMode,
        /// The type matched: the enum a boxed subject holds.
        ty: ?TypeId,
        error_set: bool,
        /// The subject without its `?` / `!`.
        subject: Sexp,
        boxed: bool,
        /// The subject as Zig that reads it again without evaluating it
        /// again (`evalSubject`), or empty when nothing reads it twice.
        reread: []const u8 = "",
        /// A `match <x` of a value no binding holds: it was evaluated
        /// into `reread`, which the arm then takes.
        temp: bool = false,
        /// A read match switches on its subject where it is
        /// (`lower.matchesInPlace`).
        in_place: bool = false,
    };

    /// Whether the field or element path `e` passes through an element.
    fn throughElement(e: Sexp) bool {
        var p = e;
        while (p.isKind(.member) or p.isKind(.index)) : (p = ir.get(p, .object)) {
            if (p.isKind(.index)) return true;
        }
        return false;
    }

    /// `(match scrutinee arm...)` → `switch`. In value position each arm
    /// yields a value. A match with a guarded arm, or on text, picks its
    /// arm first (`emitGuardedMatch`).
    /// `hook`, when not `null`, writes each arm's block in place of its
    /// body, by `hook.arm(emitter, index, prelude)`: the arms of the
    /// `match` an `as` with a pattern is (`emitChain`).
    fn emitMatch(self: *Emitter, sexp: Sexp, value_pos: bool, hook: anytype) Error!void {
        const scrutinee = ir.Match.subject(sexp);
        // An enum in a box or behind a handle is switched on where it is.
        const scrut_ty = self.facts.node(.matchedType, sexp);
        const decided = (try self.need(self.lowered.?.choiceOf(sexp), sexp)).answers;
        var info: MatchInfo = .{
            .match = sexp,
            .mode = decided.mode,
            .ty = scrut_ty,
            .error_set = if (scrut_ty) |t| self.isErrorSetTy(t) else false,
            // `match ?t` / `match !t` switch on the value viewed.
            .subject = viewedPlace(scrutinee),
            .boxed = scrut_ty != null and scrut_ty.? != self.typeOf(scrutinee).?,
            .in_place = decided.in_place,
        };
        const guarded = decided.selects;
        // A `match !x` binding of the whole value points at the place, and
        // a `match <x` arm with alternatives drops the value from it: the
        // subject is read again.
        const rereads = decided.rereads;
        // Evaluating the subject first, or holding the value it is a part
        // of (`Header.held`), takes a block around the match.
        const held = self.facts.node(.headerOf, sexp) == .held;
        const block = if (decided.block) try self.fmt("__rig_match_{d}", .{self.nextId()}) else "";
        var held_mark: ?usize = null;
        defer if (held_mark) |m| self.hoisted.shrinkRetainingCapacity(m);
        if (block.len > 0) {
            if (value_pos) try self.w.print("{s}: ", .{block});
            try self.openBrace();
            if (held) held_mark = try self.emitHeld(sexp);
            try self.evalSubject(&info);
            if (guarded) {
                try self.emitGuardedMatch(sexp, value_pos, info, block, hook);
                try self.w.writeAll("\n");
                return self.closeBrace();
            }
            try self.writeIndent(self.indent);
            if (value_pos) try self.w.print("break :{s} ", .{block});
        } else if (rereads) info.reread = try self.placeText(info);
        // An error that carries fields is switched on by its code, and
        // read again through its place for its fields.
        const err_value = info.error_set and info.ty != null and self.isErrorValueTy(self.peelViews(info.ty.?));
        if (err_value and info.reread.len == 0) info.reread = try self.placeText(info);
        const place = info.reread;
        const subject = info.subject;
        try self.w.writeAll("switch (");
        // An open set's `_` arm matches none of the members it has
        // today, which Zig rejects as an unreachable `else`: the switch
        // is on any error.
        const open_default = info.error_set and info.ty != null and self.facts.layout(.isOpenErrorSet, self.peelViews(info.ty.?)) and for (ir.Match.arms(sexp)) |arm| {
            if (try self.catchesAll(arm)) break true;
        } else false;
        if (open_default) try self.w.writeAll("@as(anyerror, ");
        // A plain enum holds a named tag in safe code, which the switch
        // states rather than tests (`rig.namedTag`); inside `raw`, Zig
        // tests it.
        const named_tag = !info.error_set and info.ty != null and self.raw_depth == 0 and self.facts.layout(.isPlainEnum, self.peelViews(info.ty.?));
        if (named_tag) try self.w.writeAll(rt(.namedTag) ++ "(");
        if (err_value and info.mode == .consume and !info.temp) {
            // `match <e` takes the error as it tests its code; each arm
            // then owns what it reads again through the place.
            var buf: Writer.Allocating = .init(self.arena.allocator());
            {
                const saved_w = self.w;
                self.w = &buf.writer;
                defer self.w = saved_w;
                try self.emitBare(subject);
            }
            try self.writeErrorCode(info.ty.?, buf.written());
        } else if (err_value) {
            try self.writeErrorCode(info.ty.?, place);
        } else if (info.temp or (info.reread.len > 0 and info.mode != .consume)) {
            try self.w.writeAll(info.reread);
        } else if (self.headerPoints(subject)) {
            // A place reached through temporaries is switched on where it
            // is, so each payload captured by pointer is the place's own.
            try self.emitSubjectPtr(subject, info.mode == .write);
            try self.w.writeAll(".*");
            if (info.boxed) try self.writeMatchReach(self.typeOf(subject).?);
        } else if (info.mode == .write and (try self.answers(subject)).hands == .place and throughElement(subject)) {
            // A place through an element that a write match writes is
            // switched on where it is (a List's element reads as a
            // value): `(&v.slot(i).*).*`.
            try self.w.writeAll("(");
            try self.emitSubjectPtr(subject, true);
            try self.w.writeAll(").*");
            if (info.boxed) try self.writeMatchReach(self.typeOf(subject).?);
        } else {
            // A match on a call returning a view held by pointer
            // switches on the value it points to, where it is: a header
            // with temporaries yields the pointer, never the value.
            const by_ptr = !(try self.hasStorage(subject)) and self.isPtrViewExpr(subject);
            const h = try self.openHeader(subject);
            if (by_ptr and h.label.len > 0) {
                try self.emitWriteViewPtr(subject);
                try self.closeHeader(h);
                try self.w.writeAll(".*");
            } else {
                if (by_ptr or self.switchesThroughName(subject)) try self.emitSwitchDeref(subject) else {
                    const saved_path = self.subject_path;
                    defer self.subject_path = saved_path;
                    self.subject_path = subject;
                    // A value built of constants is switched on at run
                    // time: its payloads are not constants.
                    const fixed = info.mode == .read and !info.boxed and isZigComptimeIn(self, subject, 0);
                    try self.openFixed(fixed, subject);
                    try self.emitBare(subject);
                    try self.closeFixed(fixed, subject);
                }
                if (info.boxed) try self.writeMatchReach(self.typeOf(subject).?);
                try self.closeHeader(h);
            }
            if (by_ptr and h.label.len > 0 and info.boxed) try self.writeMatchReach(self.typeOf(subject).?);
        }
        if (named_tag) try self.w.writeAll(")");
        if (open_default) try self.w.writeAll(")");
        try self.w.writeAll(") ");
        try self.openBrace();

        var has_default = false;
        for (ir.Match.arms(sexp), 0..) |arm, arm_i| {
            const pattern = ir.Arm.pattern(arm);
            const body = ir.Arm.body(arm);
            try self.writeIndent(self.indent);
            try self.pushScope();
            defer self.popScope() catch {};

            var prelude: Prelude = .{};
            if (try self.catchesAll(arm)) {
                has_default = true;
                try self.w.writeAll("else => ");
                const named = !std.mem.eql(u8, self.srcText(pattern), "_");
                if (err_value and info.mode != .consume) {
                    // The whole error, read where it is.
                    if (named) prelude.aliases = try self.wholeBinding(pattern, place, info, body);
                } else switch (info.mode) {
                    .read => if (named) try self.emitCapture(pattern),
                    .write => if (named) {
                        prelude.aliases = try self.wholeAlias(pattern, try self.fmt("&{s}", .{place}), .nil);
                    },
                    .consume => {
                        const whole = try self.hiddenStorage(arm, .whole, .owned, .fresh);
                        // An error's code is all the switch gives; the
                        // error the match took is read again where it was.
                        if (err_value) prelude.head = try self.fmt("const {s} = {s};", .{ whole, place }) else try self.w.print("|{s}| ", .{whole});
                        const head = prelude.head;
                        prelude = try self.ownedParts(&.{if (named) pattern else .nil}, &.{.{ .expr = whole }}, .nil);
                        prelude.head = head;
                    },
                }
            } else if (pattern.isKind(.set_pattern) and err_value and self.isErrorValueTy(self.peelViews(self.typeOf(pattern) orelse info.ty.?))) {
                // `g: E =>` of an error that carries fields: `g` is the
                // error itself, which every set's value is laid out as;
                // under `match <e`, the arm owns it.
                try self.writePatternHead(pattern, info);
                try self.w.writeAll(" => ");
                if (info.mode == .consume) {
                    const whole = try self.hiddenStorage(arm, .whole, .owned, .fresh);
                    prelude = try self.ownedParts(&.{ir.SetPattern.name(pattern)}, &.{.{ .expr = whole }}, .nil);
                    prelude.head = try self.fmt("const {s} = {s};", .{ whole, place });
                } else prelude.aliases = try self.wholeAlias(ir.SetPattern.name(pattern), place, body);
            } else if (pattern.isKind(.set_pattern)) {
                // `g: E =>`: `g` is the prong's capture, which Zig gives
                // the set of the members the prong lists, a subset of `E`.
                try self.writePatternHead(pattern, info);
                try self.w.writeAll(" => ");
                const name = ir.SetPattern.name(pattern);
                const cap = try self.fmt("__rig_set_{d}", .{name.src.pos});
                var buf: Writer.Allocating = .init(self.arena.allocator());
                {
                    const saved_w = self.w;
                    self.w = &buf.writer;
                    defer self.w = saved_w;
                    try self.w.writeAll("@as(");
                    try self.emitTypeTy(self.typeOf(pattern) orelse return self.unsupported(pattern, "an untyped set pattern"));
                    try self.w.print(", {s})", .{cap});
                }
                prelude.aliases = try self.wholeAlias(name, buf.written(), ir.Arm.body(arm));
                if (prelude.aliases.len > 0) try self.w.print("|{s}| ", .{cap});
            } else if (self.facts.node(.altsBind, pattern)) {
                prelude = try self.altsProng(arm, info);
            } else {
                try self.writePatternHead(pattern, info);
                try self.w.writeAll(" => ");
                const captures: []const Sexp = if (pattern.isKind(.variant_pattern)) self.facts.node(.payloadBindings, pattern) orelse &.{} else &.{};
                // The one member a pattern names: a variant, or an error
                // set's member (`E.name`); none for alternatives.
                const vname: []const u8 = if (pattern.isKind(.variant_pattern)) self.srcText(rig.variantPatternName(pattern)) else if (pattern.isKind(.enum_lit) or pattern.isKind(.member)) self.srcText(ir.get(pattern, .name)) else "";
                // The arm's own set, where the subject may be of several.
                var arm_info = info;
                if (info.error_set) arm_info.ty = self.typeOf(pattern) orelse info.ty;
                if (info.mode == .consume) {
                    // The arm owns the value: each field is bound or
                    // dropped at the end of the arm.
                    const fields = if (vname.len > 0) self.variantPayload(arm_info.ty.?, vname) orelse &.{} else &.{};
                    if (vname.len == 0) {
                        // Alternatives: the value is dropped from where it
                        // was, copied before the arm can reassign it.
                        const whole = try self.hiddenStorage(arm, .whole, .owned, .fresh);
                        prelude = try self.ownedParts(&.{.nil}, &.{.{ .expr = whole }}, .nil);
                        prelude.head = try self.fmt("const {s} = {s};", .{ whole, place });
                    } else if (fields.len > 0 and err_value) {
                        // A member's fields, taken from the error's bytes.
                        const payload = try self.hiddenStorage(arm, .payload, .owned, .fresh);
                        prelude = try self.consumedPayload(pattern, fields, payload, .nil);
                        var buf: Writer.Allocating = .init(self.arena.allocator());
                        {
                            const saved_w = self.w;
                            self.w = &buf.writer;
                            defer self.w = saved_w;
                            try self.w.print("const {s} = {s}.takeFields(", .{ payload, place });
                            try self.emitMemberFieldsTy(arm_info.ty.?, vname);
                            try self.w.writeAll(");");
                        }
                        prelude.head = buf.written();
                    } else if (fields.len > 0) {
                        const payload = try self.hiddenStorage(arm, .payload, .owned, .fresh);
                        try self.w.print("|{s}| ", .{payload});
                        prelude = try self.consumedPayload(pattern, fields, payload, .nil);
                    }
                } else if (captures.len > 0 and err_value) {
                    // A member's fields, read in place from the error.
                    const set = self.typeOf(pattern) orelse info.ty.?;
                    var buf: Writer.Allocating = .init(self.arena.allocator());
                    {
                        const saved_w = self.w;
                        self.w = &buf.writer;
                        defer self.w = saved_w;
                        try self.w.print("{s}.fieldsAs(", .{place});
                        try self.emitMemberFieldsTy(set, vname);
                        try self.w.writeAll(")");
                    }
                    prelude.aliases = try self.payloadAliases(pattern, arm_info, vname, .{ .expr = buf.written() }, .nil);
                } else if (captures.len > 0) {
                    prelude.aliases = try self.payloadAliases(pattern, info, vname, .{ .arm = arm }, .nil);
                    // A payload a read binds as a view is reached in place.
                    const by_ptr = info.mode == .write or for (prelude.aliases) |a| {
                        if (a.addr) break true;
                    } else false;
                    if (prelude.aliases.len > 0) try self.w.print("|{s}{s}| ", .{ if (by_ptr) "*" else "", prelude.aliases[0].payload });
                }
            }
            if (@TypeOf(hook) != @TypeOf(null)) {
                try hook.arm(self, arm_i, prelude);
            } else if (value_pos) try self.emitValueBlock(body, prelude, self.typeOf(sexp)) else try self.emitBodyWith(body, prelude);
            try self.w.writeAll(",\n");
        }
        try self.closeBrace();
        if (block.len > 0) {
            if (value_pos) try self.w.writeAll(";");
            try self.w.writeAll("\n");
            try self.closeBrace();
        }
    }

    /// Evaluate the subject once, into `info.reread`, as its `subject`
    /// var holds it: a field path as it is, an element by its address, a
    /// value no binding holds (a call's result, or what `match <` takes
    /// from one) into a local.
    fn evalSubject(self: *Emitter, info: *MatchInfo) Error!void {
        const by = (self.varOf(info.match, .subject) orelse {
            info.reread = try self.placeText(info.*);
            return;
        }).by;
        const name = try self.hiddenStorage(info.match, .subject, by, .next);
        const value = if (info.subject.isKind(.move)) ir.Move.operand(info.subject) else info.subject;
        if ((try self.hasStorage(value)) and !info.subject.isKind(.move) and self.lowered.?.tempsOf(value).len == 0) {
            // Read by no arm (`_ => 1`), the subject is still evaluated
            // once, for its index's test: the discard keeps Zig from
            // rejecting an unused constant.
            try self.line("const {s} = &{s}; _ = &{s};", .{ name, try self.placeText(info.*), name });
            info.reread = try self.fmt("{s}.*", .{name});
            return;
        }
        // A place reached through temporaries is held as its address,
        // which the header's block yields, and a view a call returns
        // (`match get(e)`) as the pointer it is, never copied: the
        // bindings view the value it points to.
        const points = self.headerPoints(value);
        if (!info.subject.isKind(.move) and (points or self.isPtrViewExpr(value))) {
            try self.writeIndent(self.indent);
            try self.w.print("const {s} = ", .{name});
            if (points) try self.emitSubjectPtr(value, info.mode == .write) else {
                const h = try self.openHeader(value);
                try self.emitWriteViewPtr(value);
                try self.closeHeader(h);
            }
            try self.w.print("; _ = &{s};\n", .{name});
            var buf: Writer.Allocating = .init(self.arena.allocator());
            {
                const saved_w = self.w;
                self.w = &buf.writer;
                defer self.w = saved_w;
                // A generic read view is reached where it points, or
                // where its instance's copy is held (`rig.viewedPtr`).
                if (self.genericReadViewOf(value)) |inner| {
                    try self.w.writeAll(rt(.viewedPtr) ++ "(");
                    try self.emitTypeTy(inner);
                    try self.w.print(", &{s}).*", .{name});
                } else try self.w.print("{s}.*", .{name});
                if (info.boxed) try self.writeMatchReach(self.typeOf(value).?);
            }
            info.reread = buf.written();
            return;
        }
        try self.writeIndent(self.indent);
        try self.w.print("var {s}", .{name});
        if (self.typeOf(value)) |t| {
            try self.w.writeAll(": ");
            // A write slice a call returns (`![]T`) is held as the slice
            // it is, its elements written through it.
            const held = switch (self.facts.types.get(t)) {
                .write_view => |inner| if (self.facts.types.get(inner) == .slice) t else self.peelViews(t),
                else => self.peelViews(t),
            };
            try self.emitTypeTy(held);
        }
        try self.w.writeAll(" = ");
        const h = try self.openHeader(value);
        if (self.isPtrViewExpr(value)) try self.emitDeref(value) else try self.emitBare(value);
        if (info.boxed and self.lowered.?.tempsOf(value).len > 0) try self.w.writeAll(".value.*");
        try self.closeHeader(h);
        try self.w.print("; _ = &{s};\n", .{name});
        try self.poisonAtExit(name);
        info.reread = name;
        info.temp = info.mode == .consume;
    }

    /// Whether `e` is the `match` subject being emitted, or a field or
    /// element path on the way to it from the name it starts at
    /// (`subject_path`).
    fn onSubjectPath(self: *const Emitter, e: Sexp) bool {
        var p = self.subject_path;
        while (p != .nil) {
            if (p.isKind(.move) or p.isKind(.read) or p.isKind(.write)) {
                p = ir.get(p, .operand);
                continue;
            }
            if (sameNode(p, e)) return true;
            if (!p.isKind(.member) and !p.isKind(.index)) return false;
            p = ir.get(p, .object);
        }
        return false;
    }

    /// `rig.viewedPtr(T, &view).*`: the `T` a generic read view held at
    /// `view`, a name, a field, or an element, reaches in place: the
    /// value the view points to, or the copy it holds. The caller writes
    /// `view` between `open` and `close`.
    fn writeViewedPtrOpen(self: *Emitter, inner: TypeId) Error!void {
        try self.w.writeAll(rt(.viewedPtr) ++ "(");
        try self.emitTypeTy(inner);
        try self.w.writeAll(", &");
    }

    /// The Zig place of a match's subject, for `match !x` and `match <x`
    /// (whose subject is a binding).
    fn placeText(self: *Emitter, info: MatchInfo) Error![]const u8 {
        var buf: Writer.Allocating = .init(self.arena.allocator());
        const saved_w = self.w;
        self.w = &buf.writer;
        defer self.w = saved_w;
        const saved_path = self.subject_path;
        defer self.subject_path = saved_path;
        self.subject_path = info.subject;
        try self.emitPlace(if (info.subject.isKind(.move)) ir.Move.operand(info.subject) else info.subject);
        if (info.boxed) try self.writeMatchReach(self.typeOf(info.subject).?);
        return buf.written();
    }

    /// The enum a match on a `ty` in a box or behind a handle switches
    /// on: `.value` for each box (a pointer) and handle on the way, the
    /// value itself at the end.
    fn writeMatchReach(self: *Emitter, ty: TypeId) Error!void {
        var t = self.facts.layout(.unwrapViews, ty);
        var ptr = false;
        while (true) {
            switch (self.facts.types.get(t)) {
                .shared => |inner| {
                    try self.w.writeAll(if (ptr) ".*.value" else ".value");
                    t = self.facts.layout(.unwrapViews, inner);
                    ptr = false;
                    continue;
                },
                else => {},
            }
            const inner = self.facts.layout(.boxedType, t) orelse break;
            try self.w.writeAll(".value");
            // A view the box holds is a pointer to the value.
            if (self.isPtrViewTy(inner)) try self.w.writeAll(".*");
            t = self.facts.layout(.unwrapViews, inner);
            ptr = true;
        }
        if (ptr) try self.w.writeAll(".*");
    }

    /// The prong head of a pattern that is not a catch-all: a literal, a
    /// variant, a range, or alternatives.
    fn writePatternHead(self: *Emitter, pattern: Sexp, info: MatchInfo) Error!void {
        // A member of an error set is matched by its code.
        const saved_codes = self.error_codes;
        defer self.error_codes = saved_codes;
        if (info.error_set) self.error_codes = true;
        if (pattern.isKind(.alt_pattern)) {
            for (ir.AltPattern.alts(pattern), 0..) |alt, i| {
                if (i > 0) try self.w.writeAll(", ");
                try self.writePatternHead(alt, info);
            }
            return;
        }
        // `g: E =>`: each member of every set `E` stands for.
        if (pattern.isKind(.set_pattern)) {
            const members = (try self.facts.setPatternMembers(pattern, self.arena.allocator())) orelse return self.unsupported(pattern, "an unchecked set pattern");
            for (members, 0..) |m, i| {
                if (i > 0) try self.w.writeAll(", ");
                try self.w.writeAll("error.");
                try writeErrorName(self.w, m.facts, m.set, m.name);
            }
            return;
        }
        // A member of an error set with fields, by its code.
        if (pattern.isKind(.variant_pattern) and info.error_set) {
            return self.writeError(self.typeOf(pattern) orelse info.ty.?, self.srcText(rig.variantPatternName(pattern)), pattern);
        }
        if (pattern.isKind(.enum_lit) and info.error_set) {
            // Sema gave `.name` against an error the type of its set.
            return self.writeError(self.typeOf(pattern) orelse return self.unsupported(pattern, "an untyped error"), self.srcText(ir.EnumLit.name(pattern)), pattern);
        }
        if (pattern.isKind(.enum_lit) or pattern.isKind(.variant_pattern)) {
            return self.w.print(".{f}", .{ident(self.srcText(ir.get(pattern, .name)))});
        }
        if (pattern.isKind(.range_pattern)) {
            // `lo..hi` is half-open, `lo..=hi` inclusive; Zig's
            // `lo...hi` is inclusive. Sema
            // checked both bounds are constants.
            const b = try self.rangeBounds(pattern);
            return self.w.print("{d}...{d}", .{ b[0], b[1] });
        }
        // A constant's name compares with its value.
        if (self.facts.patternConst(pattern)) |value| return switch (value) {
            .int => |v| self.w.print("{d}", .{v}),
            .boolean => |b| self.w.writeAll(if (b) "true" else "false"),
            .variant => |name| self.w.print(".{f}", .{ident(name)}),
        };
        try self.emitExpr(pattern);
    }

    /// The inclusive bounds of range pattern `lo..hi` or `lo..=hi`.
    fn rangeBounds(self: *Emitter, pattern: Sexp) Error![2]Wide {
        const lo = self.facts.constIntOf(ir.RangePattern.lo(pattern)) orelse return self.unsupported(pattern, "this range pattern");
        const hi = self.facts.constIntOf(ir.RangePattern.hi(pattern)) orelse return self.unsupported(pattern, "this range pattern");
        return .{ lo, if (rig.isInclusive(pattern)) hi else hi - 1 };
    }

    /// Whether the pattern of `arm` takes every value (`lower.catchesAll`).
    fn catchesAll(self: *Emitter, arm: Sexp) Error!bool {
        return (try self.need(self.lowered.?.armOf(arm), arm)).catch_all;
    }

    /// `x => ...` binding the whole value as `expr`, when the arm uses it
    /// (in `used_in`, when given).
    fn wholeAlias(self: *Emitter, pattern: Sexp, expr: []const u8, used_in: Sexp) Error![]const Alias {
        const local = self.usedPayloadLocal(pattern, used_in) orelse return &.{};
        const stored = try self.declare(local, self.srcText(pattern));
        return self.arena.allocator().dupe(Alias, &.{.{ .zig_name = stored.zig_name, .payload = expr, .field = "" }});
    }

    /// The catch-all binding `pattern` of the matched value `subj`, used
    /// in `used_in`: its address for a write view, and for a read one
    /// captured by address (`lower.catchAllByAddress`, as `emitCapture`
    /// decides it), the value for a copy.
    fn wholeBinding(self: *Emitter, pattern: Sexp, subj: []const u8, info: MatchInfo, used_in: Sexp) Error![]const Alias {
        const local = self.usedPayloadLocal(pattern, used_in) orelse return &.{};
        const t = local.ty orelse return self.unsupported(pattern, "a catch-all binding of unknown type");
        if (info.mode == .write) return self.wholeAlias(pattern, try self.fmt("&{s}", .{subj}), used_in);
        // A `?String` views the bytes of the text matched.
        if (t == self.facts.types.string_view_id) {
            const stored = try self.declare(payloadPointee(local, false), self.srcText(pattern));
            return self.arena.allocator().dupe(Alias, &.{.{ .zig_name = stored.zig_name, .payload = try self.fmt(rt(.stringBytes) ++ "({s})", .{subj}), .field = "" }});
        }
        const by_addr = try self.byAddress(pattern);
        const stored = try self.declare(payloadPointee(local, by_addr and !self.isPtrViewTy(t)), self.srcText(pattern));
        const expr = if (by_addr) try self.fmt("&{s}", .{subj}) else subj;
        return self.arena.allocator().dupe(Alias, &.{.{ .zig_name = stored.zig_name, .payload = expr, .field = "" }});
    }

    /// The binding `g` of `g: E` (used in `used_in`) in an arm whose test
    /// checked that the subject `subj` is an `E`: the error itself where
    /// `E` carries fields, which every set's value is laid out as, and
    /// otherwise the subject's code as an `E`.
    fn setBinding(self: *Emitter, pattern: Sexp, info: MatchInfo, subj: []const u8, used_in: Sexp) Error![]const Alias {
        const name = ir.SetPattern.name(pattern);
        const set = self.typeOf(pattern) orelse return &.{};
        const err_value = self.matchesErrorValue(info);
        if (err_value and self.isErrorValueTy(self.peelViews(set))) return self.wholeAlias(name, subj, used_in);
        var buf: Writer.Allocating = .init(self.arena.allocator());
        {
            const saved_w = self.w;
            self.w = &buf.writer;
            defer self.w = saved_w;
            try self.w.writeAll("@as(");
            try self.emitTypeTy(set);
            try self.w.print(", @errorCast({s}{s}))", .{ subj, if (err_value) ".code" else "" });
        }
        return self.wholeAlias(name, buf.written(), used_in);
    }

    /// The prong of an arm of alternatives that bind names
    /// (`Facts.altsBind`): an `inline` prong, which Zig writes once per
    /// variant, capturing the payload and the tag. Each binding reads its
    /// variant's field by the tag, known in each instance; under `match
    /// <x` each instance owns its payload, and drops the fields its
    /// variant does not bind.
    fn altsProng(self: *Emitter, arm: Sexp, info: MatchInfo) Error!Prelude {
        const pattern = ir.Arm.pattern(arm);
        const alts = ir.AltPattern.alts(pattern);
        const a = self.arena.allocator();
        try self.w.writeAll("inline ");
        try self.writePatternHead(pattern, info);
        try self.w.writeAll(" => ");
        // The alternative whose leaves name the symbols, and each
        // alternative's variant.
        const first = blk: for (alts) |alt| {
            if (!alt.isKind(.variant_pattern)) continue;
            for (self.facts.node(.payloadBindings, alt) orelse continue) |b| if (b == .src and self.facts.node(.symbolOf, b) != null) break :blk alt;
        } else return self.unsupported(pattern, "alternatives that bind no name");
        const first_name = self.srcText(rig.variantPatternName(first));
        const first_binds = self.facts.node(.payloadBindings, first).?;
        const first_fields = self.variantPayload(info.ty.?, first_name) orelse return self.unsupported(first, "this payload pattern");
        const tag = try self.fmt("__rig_tag_{d}", .{self.nextId()});
        if (info.mode == .consume) {
            const payload = try self.hiddenStorage(arm, .payload, .owned, .fresh);
            try self.w.print("|{s}, {s}| ", .{ payload, tag });
            var prelude = try self.consumedPayload(first, first_fields, payload, .nil);
            const owned = try a.dupe(OwnedBinding, prelude.owned);
            for (owned) |*o| o.expr = try self.altSwitch(.{ .tag = tag, .reads = try self.altReads(alts, o.local.sym, info), .enum_ty = info.ty.? }, payload, false, false);
            prelude.owned = owned;
            prelude.drops = &.{};
            prelude.alt_drops = try self.altDrops(alts, info, tag, payload, false, .nil);
            return prelude;
        }
        const aliases = try a.dupe(Alias, try self.payloadAliases(first, info, first_name, .{ .arm = arm }, .nil));
        if (aliases.len == 0) return .{};
        // The aliases are the used bindings, in field order.
        var j: usize = 0;
        for (first_binds) |b| {
            const local = self.usedPayloadLocal(b, .nil) orelse continue;
            aliases[j].alts = .{ .tag = tag, .reads = try self.altReads(alts, local.sym, info), .enum_ty = info.ty.? };
            j += 1;
        }
        const by_ptr = info.mode == .write or for (aliases) |al| {
            if (al.addr) break true;
        } else false;
        try self.w.print("|{s}{s}, {s}| ", .{ if (by_ptr) "*" else "", aliases[0].payload, tag });
        return .{ .aliases = aliases };
    }

    /// Whether binding `i` of variant pattern `pattern` binds the value
    /// inside its optional field, `r?` (`Facts.payloadTests`).
    fn unwraps(self: *Emitter, pattern: Sexp, i: usize) bool {
        const tests = self.facts.node(.payloadTests, pattern) orelse return false;
        return i < tests.len and tests[i] == .some;
    }

    /// What alternatives `alts` read for the name of symbol `sym`, once
    /// per variant (alternatives of one variant, which test its optional
    /// fields apart, bind the name to one field): the field, and whether
    /// the binding is the value inside it (`r?`, `Facts.payloadTests`).
    fn altReads(self: *Emitter, alts: []const Sexp, sym: SymbolId, info: MatchInfo) Error![]const AltRead {
        var reads: std.ArrayList(AltRead) = .empty;
        next: for (alts) |alt| {
            if (!alt.isKind(.variant_pattern)) return self.unsupported(alt, "an alternative that does not bind the name");
            const variant = self.srcText(rig.variantPatternName(alt));
            for (reads.items) |r| if (std.mem.eql(u8, r.variant, variant)) continue :next;
            const fields = self.variantPayload(info.ty.?, variant) orelse return self.unsupported(alt, "this payload pattern");
            const tests = self.facts.node(.payloadTests, alt);
            const at = for (self.facts.node(.payloadBindings, alt) orelse &.{}, 0..) |b, i| {
                if (b == .src and self.facts.node(.symbolOf, b) == sym and i < fields.len) break i;
            } else return self.unsupported(alt, "an alternative that does not bind the name");
            try reads.append(self.arena.allocator(), .{ .variant = variant, .field = fields[at].name, .unwrap = if (tests) |t| t[at] == .some else false });
        }
        return reads.items;
    }

    /// `switch (tag) { .a => payload.f, ... }`: the read each variant of
    /// alternatives makes of its field of `payload` (`fieldRead`), by the
    /// tag; `else` only for the variants they leave out, which no value
    /// that reaches it holds.
    fn altSwitch(self: *Emitter, alts: AltFields, payload: []const u8, addr: bool, bytes: bool) Error![]const u8 {
        var buf: Writer.Allocating = .init(self.arena.allocator());
        try buf.writer.print("switch ({s}) {{ ", .{alts.tag});
        for (alts.reads) |r| {
            const base = if (alts.per_variant) try self.fmt("{s}.{f}", .{ payload, ident(r.variant) }) else payload;
            try buf.writer.print(".{f} => {s}, ", .{ ident(r.variant), try self.fieldRead(base, r.field, addr, bytes, r.unwrap) });
        }
        if (alts.reads.len < self.facts.layout(.enumVariantCount, alts.enum_ty) orelse 0) try buf.writer.writeAll("else => unreachable ");
        try buf.writer.writeAll("}");
        return buf.written();
    }

    /// The read of field `field` of `base` that a payload binding makes:
    /// its address (`addr`), its bytes (`bytes`, a String field read as a
    /// view), and, for `r?`, the value inside the optional field, which
    /// the arm's test found there (`unwrap`).
    fn fieldRead(self: *Emitter, base: []const u8, field: []const u8, addr: bool, bytes: bool, unwrap: bool) Error![]const u8 {
        const by_addr = addr and !bytes;
        const tail: []const u8 = if (bytes) ".bytes()" else "";
        if (unwrap) return self.fmt("{s}({s}{s}.{f}).?{s}", .{ if (by_addr) rt(.somePtr) else rt(.some), if (by_addr) "&" else "", base, ident(field), tail });
        return self.fmt("{s}{s}.{f}{s}", .{ if (by_addr) "&" else "", base, ident(field), tail });
    }

    /// The first alternative of `pattern` that binds a name, whose leaves
    /// name the symbols every alternative binds.
    fn firstBinding(self: *Emitter, pattern: Sexp) ?Sexp {
        for (ir.AltPattern.alts(pattern)) |alt| {
            if (!alt.isKind(.variant_pattern)) continue;
            for (self.facts.node(.payloadBindings, alt) orelse continue) |b| if (b == .src and self.facts.node(.symbolOf, b) != null) return alt;
        }
        return null;
    }

    /// The variant alternative `alt` names.
    fn altVariant(self: *Emitter, alt: Sexp) []const u8 {
        return self.srcText(if (alt.isKind(.variant_pattern)) rig.variantPatternName(alt) else ir.get(alt, .name));
    }

    /// The bindings of alternatives `pattern` that `used_in` uses, on a
    /// match that picked the arm first (`emitGuardedMatch`): each reads
    /// its field through the variant `subj` holds.
    fn selectedAlts(self: *Emitter, pattern: Sexp, info: MatchInfo, subj: []const u8, used_in: Sexp) Error![]const Alias {
        const a = self.arena.allocator();
        const alts = ir.AltPattern.alts(pattern);
        const first = self.firstBinding(pattern) orelse return &.{};
        const name = self.srcText(rig.variantPatternName(first));
        const binds = self.facts.node(.payloadBindings, first).?;
        const aliases = try a.dupe(Alias, try self.payloadAliases(first, info, name, .{ .expr = subj }, used_in));
        var j: usize = 0;
        for (binds) |b| {
            const local = self.usedPayloadLocal(b, used_in) orelse continue;
            aliases[j].alts = .{ .tag = subj, .reads = try self.altReads(alts, local.sym, info), .enum_ty = info.ty.?, .per_variant = true };
            j += 1;
        }
        return aliases;
    }

    /// The bindings of alternatives `pattern` a `match <x` arm owns, from
    /// `whole`, the value the arm took; each variant drops the fields it
    /// does not bind.
    fn selectedOwnedAlts(self: *Emitter, pattern: Sexp, info: MatchInfo, whole: []const u8, used_in: Sexp) Error!Prelude {
        const a = self.arena.allocator();
        const alts = ir.AltPattern.alts(pattern);
        const first = self.firstBinding(pattern) orelse return self.unsupported(pattern, "alternatives that bind no name");
        const first_name = self.srcText(rig.variantPatternName(first));
        const first_fields = self.variantPayload(info.ty.?, first_name) orelse return self.unsupported(first, "this payload pattern");
        var prelude = try self.consumedPayload(first, first_fields, try self.fmt("{s}.{f}", .{ whole, ident(first_name) }), used_in);
        const owned = try a.dupe(OwnedBinding, prelude.owned);
        for (owned) |*o| o.expr = try self.altSwitch(.{ .tag = whole, .reads = try self.altReads(alts, o.local.sym, info), .enum_ty = info.ty.?, .per_variant = true }, whole, false, false);
        prelude.owned = owned;
        prelude.drops = &.{};
        prelude.alt_drops = try self.altDrops(alts, info, whole, whole, true, used_in);
        return prelude;
    }

    /// The parts of its payload each variant of alternatives `alts`
    /// leaves unbound (no binding `used_in` uses), which a `match <x` arm
    /// drops when the value, by `tag`, is of that variant: each variant's
    /// once, as alternatives of one variant bind the same fields.
    /// `per_variant`: the payload is `payload.variant`, else `payload`.
    fn altDrops(self: *Emitter, alts: []const Sexp, info: MatchInfo, tag: []const u8, payload: []const u8, per_variant: bool, used_in: Sexp) Error![]const AltDrop {
        const a = self.arena.allocator();
        var drops: std.ArrayList(AltDrop) = .empty;
        next: for (alts, 0..) |alt, j| {
            const v = self.altVariant(alt);
            for (alts[0..j]) |earlier| if (std.mem.eql(u8, v, self.altVariant(earlier))) continue :next;
            const fields = self.variantPayload(info.ty.?, v) orelse continue;
            const binds: []const Sexp = if (alt.isKind(.variant_pattern)) self.facts.node(.payloadBindings, alt) orelse &.{} else &.{};
            const base = if (per_variant) try self.fmt("{s}.{f}", .{ payload, ident(v) }) else payload;
            for (fields, 0..) |f, i| {
                const b: Sexp = if (i < binds.len) binds[i] else .nil;
                const kept = b == .src and !std.mem.eql(u8, self.srcText(b), "_") and self.usedPayloadLocal(b, used_in) != null;
                if (!kept) try drops.append(a, .{ .tag = tag, .variant = v, .expr = try self.fmt("{s}.{f}", .{ base, ident(f.name) }) });
            }
        }
        return drops.items;
    }

    /// The prelude of a `match <x` arm on payload variant `fields`, held
    /// in `payload`: bound fields become owned locals, and the rest is
    /// dropped at the end of the arm.
    fn consumedPayload(self: *Emitter, pattern: Sexp, fields: []const facts.Field, payload: []const u8, used_in: Sexp) Error!Prelude {
        const captures = self.facts.node(.payloadBindings, pattern) orelse &.{};
        if (captures.len == 0) return self.ownedParts(&.{.nil}, &.{.{ .expr = payload }}, used_in);
        const parts = try self.arena.allocator().alloc(OwnedPart, fields.len);
        for (fields, parts, 0..) |f, *part, i| part.* = .{ .expr = try self.fieldRead(payload, f.name, false, false, self.unwraps(pattern, i)) };
        return self.ownedParts(captures, parts, used_in);
    }

    /// A match with a guarded arm, or on text (`lower.matchSelects`). A
    /// Zig `switch` has no guards and no strings, so the arm is picked
    /// first, trying each in order (a guard sees the bindings it names),
    /// and a `switch` on its index runs it:
    ///     { const arm = sel: { if (s == .a) { const r = s.a.r; if (r > 0) break :sel 0; } ... break :sel N; };
    ///       switch (arm) { 0 => { const r = s.a.r; body }, ..., else => unreachable } }
    /// The subject is read in place, or from a copy when it is not a
    /// place (sema rejects a temporary that owns a resource).
    fn emitGuardedMatch(self: *Emitter, sexp: Sexp, value_pos: bool, info: MatchInfo, block: []const u8, hook: anytype) Error!void {
        const id = self.nextId();
        const arms = ir.Match.arms(sexp);
        const subj = info.reread;

        // Pick the arm.
        const arm_var = try self.fmt("__rig_arm_{d}", .{id});
        const sel = try self.fmt("__rig_select_{d}", .{id});
        try self.line("const {s}: usize = {s}: {{", .{ arm_var, sel });
        self.indent += 1;
        var picked = false;
        for (arms, 0..) |arm, i| {
            const pattern = ir.Arm.pattern(arm);
            const guard = ir.Arm.guard(arm);
            const catch_all = try self.catchesAll(arm);
            try self.writeIndent(self.indent);
            if (!catch_all) {
                try self.w.writeAll("if (");
                try self.writePatternTest(pattern, info, if (self.matchesErrorValue(info)) try self.fmt("{s}.code", .{subj}) else subj, subj);
                try self.w.writeAll(") ");
            }
            if (guard == .nil) {
                try self.w.print("break :{s} @as(usize, {d});\n", .{ sel, i });
                if (catch_all) {
                    picked = true;
                    break;
                }
                continue;
            }
            try self.openBrace();
            try self.guardBindings(arm, info, subj);
            try self.writeIndent(self.indent);
            try self.w.writeAll("if (");
            try self.emitHeader(guard);
            try self.w.print(") break :{s} @as(usize, {d});\n", .{ sel, i });
            try self.closeBrace();
            try self.w.writeAll("\n");
        }
        if (!picked) try self.line("break :{s} @as(usize, {d});", .{ sel, arms.len });
        self.indent -= 1;
        try self.line("}};", .{});

        // Run it. What `match <x` takes is written once, in the
        // selection's unit, which a hook's first arm ends (`ChainArms`).
        const taken: []const u8 = if (info.mode == .consume) try self.takenText(info) else "";
        try self.writeIndent(self.indent);
        if (value_pos) try self.w.print("break :{s} ", .{block});
        try self.w.print("switch ({s}) ", .{arm_var});
        try self.openBrace();
        for (arms, 0..) |arm, i| {
            try self.writeIndent(self.indent);
            try self.w.print("{d} => ", .{i});
            try self.pushScope();
            defer self.popScope() catch {};
            // A hook's arm goes on past its body (`ChainArms`): every
            // binding is bound.
            const prelude = try self.armBindings(arm, info, subj, taken, if (@TypeOf(hook) != @TypeOf(null)) .nil else ir.Arm.body(arm));
            if (@TypeOf(hook) != @TypeOf(null)) {
                try hook.arm(self, i, prelude);
            } else if (value_pos) try self.emitValueBlock(ir.Arm.body(arm), prelude, self.typeOf(sexp)) else try self.emitBodyWith(ir.Arm.body(arm), prelude);
            try self.w.writeAll(",\n");
        }
        // No arm ran: impossible, since sema requires the arms to cover
        // every value.
        try self.line("else => unreachable,", .{});
        try self.closeBrace();
        if (value_pos) try self.w.writeAll(";");
    }

    /// The value a `match <x` arm takes, as written: the subject, or its
    /// copy when it is a temporary.
    fn takenText(self: *Emitter, info: MatchInfo) Error![]const u8 {
        if (info.temp) return info.reread;
        var buf: Writer.Allocating = .init(self.arena.allocator());
        const saved_w = self.w;
        self.w = &buf.writer;
        defer self.w = saved_w;
        try self.emitBare(info.subject);
        return buf.written();
    }

    /// Whether a match on `info` is on an error that may carry fields,
    /// which it tests by code and reads fields of through its bytes.
    fn matchesErrorValue(self: *Emitter, info: MatchInfo) bool {
        return info.error_set and info.ty != null and self.isErrorValueTy(self.peelViews(info.ty.?));
    }

    /// `subj.fieldsAs(F)`: the fields of `pattern`'s member, read through
    /// the bytes of the error `subj`.
    fn errorFieldsText(self: *Emitter, pattern: Sexp, info: MatchInfo, subj: []const u8) Error![]const u8 {
        var buf: Writer.Allocating = .init(self.arena.allocator());
        const saved_w = self.w;
        self.w = &buf.writer;
        defer self.w = saved_w;
        try self.w.print("{s}.fieldsAs(", .{subj});
        try self.emitMemberFieldsTy(self.typeOf(pattern) orelse info.ty.?, self.srcText(rig.variantPatternName(pattern)));
        try self.w.writeAll(")");
        return buf.written();
    }

    /// A Zig condition that holds when `pattern`, not a catch-all,
    /// matches `subj`, which is `whole`, or an error's code where `whole`
    /// is an error that may carry fields.
    fn writePatternTest(self: *Emitter, pattern: Sexp, info: MatchInfo, subj: []const u8, whole: []const u8) Error!void {
        if (pattern.isKind(.alt_pattern)) {
            try self.w.writeAll("(");
            for (ir.AltPattern.alts(pattern), 0..) |alt, i| {
                if (i > 0) try self.w.writeAll(" or ");
                try self.writePatternTest(alt, info, subj, whole);
            }
            return self.w.writeAll(")");
        }
        if (pattern.isKind(.range_pattern)) {
            const b = try self.rangeBounds(pattern);
            return self.w.print("({s} >= {d} and {s} <= {d})", .{ subj, b[0], subj, b[1] });
        }
        // A slice pattern tests the length: as many elements as it names,
        // or at least that many with a rest.
        if (pattern.isKind(.slice_pattern)) {
            const elems = ir.SlicePattern.elems(pattern);
            const rest = rig.sliceRest(pattern) != null;
            return self.w.print("({s}.len {s} {d})", .{ try self.sliceItems(info, subj), if (rest) ">=" else "==", elems.len - @intFromBool(rest) });
        }
        if (pattern.isKind(.set_pattern)) {
            const set = self.typeOf(pattern) orelse return self.unsupported(pattern, "an untyped set pattern");
            const members = try self.facts.errorSetMembers(set, self.arena.allocator());
            if (members.len == 0) return self.w.writeAll("false");
            try self.w.writeAll("(");
            for (members, 0..) |m, i| {
                if (i > 0) try self.w.writeAll(" or ");
                try self.w.print("{s} == error.", .{subj});
                try writeErrorName(self.w, m.facts, m.set, m.name);
            }
            return self.w.writeAll(")");
        }
        // A string compares with the subject's bytes.
        if (pattern == .src and facts.syntax.isStringLiteralText(self.srcText(pattern))) {
            try self.w.print(rt(.textIs) ++ "({s}, ", .{subj});
            try self.emitExpr(pattern);
            return self.w.writeAll(")");
        }
        const tests = if (pattern.isKind(.variant_pattern)) self.facts.node(.payloadTests, pattern) else null;
        const values = if (pattern.isKind(.variant_pattern)) self.facts.node(.payloadValues, pattern) else null;
        if (tests != null or values != null) try self.w.writeAll("(");
        try self.w.print("{s} == ", .{subj});
        try self.writePatternHead(pattern, info);
        // `.ready(r?)` and `.ready(none)` test the optional field too.
        if (tests) |ts| {
            const vname = self.srcText(rig.variantPatternName(pattern));
            const fields = self.variantPayload(info.ty.?, vname) orelse return self.unsupported(pattern, "this payload pattern");
            for (ts, fields) |t, f| if (t != .any) try self.w.print(" and " ++ rt(.somePtr) ++ "(&{s}.{f}.{f}) {s} null", .{ subj, ident(vname), ident(f.name), if (t == .some) "!=" else "==" });
        }
        // `.bad(at: 2)` tests the field's value, read once the variant
        // is known: an error's through its bytes.
        if (values) |vs| {
            const vname = self.srcText(rig.variantPatternName(pattern));
            const err_value = self.matchesErrorValue(info);
            const enum_ty = if (err_value) self.typeOf(pattern) orelse info.ty.? else info.ty.?;
            const fields = self.variantPayload(enum_ty, vname) orelse return self.unsupported(pattern, "this payload pattern");
            const payload = if (err_value) try self.errorFieldsText(pattern, info, whole) else try self.fmt("{s}.{f}", .{ whole, ident(vname) });
            for (vs, fields) |v, f| if (v != .nil) {
                // A field that holds a view tests the value it reaches: its
                // type is the matched instance's, not the one declared.
                const ty = self.facts.node(.payloadFieldOf, v) orelse return self.unsupported(v, "a payload value of no field");
                try self.w.writeAll(" and ");
                try self.writeValueTest(v, try self.fmt("{s}.{f}{s}", .{ payload, ident(f.name), try self.viewDerefs(ty) }));
            };
        }
        if (tests != null or values != null) try self.w.writeAll(")");
    }

    /// A Zig condition that holds when the field read as `field`, through
    /// any view it holds, holds payload value `v` (`Facts.payloadValues`):
    /// equals its literal, enum value, symbol, or constant's value, its
    /// text, or is in its range.
    fn writeValueTest(self: *Emitter, v: Sexp, field: []const u8) Error!void {
        if (v.isKind(.range_pattern)) {
            const b = try self.rangeBounds(v);
            return self.w.print("({s} >= {d} and {s} <= {d})", .{ field, b[0], field, b[1] });
        }
        if (v == .src and facts.syntax.isStringLiteralText(self.srcText(v)) and !self.facts.layout(.isNumeric, self.typeOf(v) orelse return self.unsupported(v, "an untyped payload value"))) {
            try self.w.print(rt(.textIs) ++ "({s}, ", .{field});
            try self.emitExpr(v);
            return self.w.writeAll(")");
        }
        try self.w.print("{s} == ", .{field});
        if (v.isKind(.enum_lit)) return self.w.print(".{f}", .{ident(self.srcText(ir.EnumLit.name(v)))});
        // A constant's name compares with its value, as it does in the
        // head (`writePatternHead`): an enum of payloads compares by tag.
        if (self.facts.patternConst(v)) |value| return switch (value) {
            .int => |n| self.w.print("{d}", .{n}),
            .boolean => |b| self.w.writeAll(if (b) "true" else "false"),
            .variant => |name| self.w.print(".{f}", .{ident(name)}),
        };
        try self.emitExpr(v);
    }

    /// Before an arm's guard: the bindings of its pattern that the guard
    /// names, read from `subj` (for `match <x`, views of the value still in
    /// `x`).
    fn guardBindings(self: *Emitter, arm: Sexp, info: MatchInfo, subj: []const u8) Error!void {
        const pattern = ir.Arm.pattern(arm);
        const guard = ir.Arm.guard(arm);
        if (try self.catchesAll(arm)) {
            const sym = self.facts.node(.symbolOf, pattern) orelse return;
            if (!self.usesSymbol(guard, sym)) return;
            const aliases = try self.wholeBinding(pattern, subj, info, .nil);
            return self.emitPrelude(.{ .aliases = aliases });
        }
        // `g: E if ... =>`: `g` is the subject as an `E`, which the arm's
        // test checked before the guard.
        if (pattern.isKind(.set_pattern)) {
            const sym = self.facts.node(.symbolOf, ir.SetPattern.name(pattern)) orelse return;
            if (!self.usesSymbol(guard, sym)) return;
            return self.emitPrelude(.{ .aliases = try self.setBinding(pattern, info, subj, guard) });
        }
        if (self.facts.node(.altsBind, pattern)) return self.emitPrelude(.{ .aliases = try self.selectedAlts(pattern, info, subj, guard) });
        if (pattern.isKind(.slice_pattern)) return self.emitPrelude(.{ .aliases = try self.sliceAliases(pattern, info, subj, guard) });
        if (!pattern.isKind(.variant_pattern)) return;
        const vname = self.srcText(rig.variantPatternName(pattern));
        const err_value = self.matchesErrorValue(info);
        const enum_ty = if (err_value) self.typeOf(pattern) orelse info.ty.? else info.ty.?;
        const fields = self.variantPayload(enum_ty, vname) orelse return self.unsupported(pattern, "this payload pattern");
        // An error's fields are read through its bytes.
        const payload = if (err_value) try self.errorFieldsText(pattern, info, subj) else try self.fmt("{s}.{f}", .{ subj, ident(vname) });
        for (self.facts.node(.payloadBindings, pattern) orelse &.{}, fields, 0..) |b, f, i| {
            const sym = self.facts.node(.symbolOf, b) orelse continue;
            if (!self.usesSymbol(guard, sym)) continue;
            const local = self.payloadLocal(b) orelse continue;
            // A write binds a pointer to each field, and a read one to a
            // field it views (`?F`) or reads in place.
            const addr = try self.byAddress(b);
            const bytes = self.bindsStringBytes(b, local.ty);
            const stored = try self.declare(payloadPointee(local, addr and !bytes), self.srcText(b));
            try self.line("const {s} = {s};", .{ stored.zig_name, try self.fieldRead(payload, f.name, addr, bytes, self.unwraps(pattern, i)) });
        }
    }

    /// The prelude that binds the names of `pattern` that `body` uses,
    /// for the arm picked by a guarded match, from `subj`.
    /// `taken`: under `match <x`, the value each arm takes, as written
    /// (`takenText`).
    fn armBindings(self: *Emitter, arm: Sexp, info: MatchInfo, subj: []const u8, taken: []const u8, body: Sexp) Error!Prelude {
        const pattern = ir.Arm.pattern(arm);
        if (info.mode == .consume) {
            // The arm takes the value: `x` is consumed now.
            const whole = try self.hiddenStorage(arm, .whole, .owned, .fresh);
            const head = try self.fmt("const {s} = {s};", .{ whole, taken });
            var prelude: Prelude = undefined;
            if (try self.catchesAll(arm)) {
                const named = !std.mem.eql(u8, self.srcText(pattern), "_");
                prelude = try self.ownedParts(&.{if (named) pattern else .nil}, &.{.{ .expr = whole }}, body);
            } else if (self.facts.node(.altsBind, pattern)) {
                prelude = try self.selectedOwnedAlts(pattern, info, whole, body);
            } else if (pattern.isKind(.variant_pattern)) {
                const vname = self.srcText(rig.variantPatternName(pattern));
                const enum_ty = if (info.error_set) self.typeOf(pattern) orelse info.ty.? else info.ty.?;
                const fields = self.variantPayload(enum_ty, vname) orelse &.{};
                const err_value = self.matchesErrorValue(info);
                // An error's fields are taken out of their block first.
                const taken_fields = if (err_value and fields.len > 0) try self.fmt("__rig_fields_{d}", .{self.nextId()}) else "";
                const payload = if (taken_fields.len > 0) taken_fields else if (err_value) try self.fmt("{s}.*", .{try self.errorFieldsText(pattern, info, whole)}) else try self.fmt("{s}.{f}", .{ whole, ident(vname) });
                prelude = try self.consumedPayload(pattern, fields, payload, body);
                if (taken_fields.len > 0) {
                    const fields_text = try self.errorFieldsText(pattern, info, whole);
                    const ty_text = fields_text[whole.len + ".fieldsAs(".len .. fields_text.len - 1];
                    prelude.head = try self.fmt("{s} const {s} = {s}.takeFields({s});", .{ head, taken_fields, whole, ty_text });
                    return prelude;
                }
            } else if (pattern.isKind(.set_pattern) and self.matchesErrorValue(info) and self.isErrorValueTy(self.peelViews(self.typeOf(pattern) orelse info.ty.?))) {
                // `g: E =>` of an error that carries fields: the arm owns
                // the error itself as `g`.
                prelude = try self.ownedParts(&.{ir.SetPattern.name(pattern)}, &.{.{ .expr = whole }}, body);
            } else {
                prelude = try self.ownedParts(&.{.nil}, &.{.{ .expr = whole }}, body);
                // `g: E =>` of a set without fields: the code taken, as an `E`.
                if (pattern.isKind(.set_pattern)) prelude.aliases = try self.setBinding(pattern, info, whole, body);
            }
            prelude.head = head;
            return prelude;
        }
        if (try self.catchesAll(arm)) {
            if (std.mem.eql(u8, self.srcText(pattern), "_")) return .{};
            return .{ .aliases = try self.wholeBinding(pattern, subj, info, body) };
        }
        // `g: E =>`: `g` is the subject as an `E`, which the arm's test
        // checked it is.
        if (pattern.isKind(.set_pattern)) return .{ .aliases = try self.setBinding(pattern, info, subj, body) };
        if (self.facts.node(.altsBind, pattern)) return .{ .aliases = try self.selectedAlts(pattern, info, subj, body) };
        if (pattern.isKind(.slice_pattern)) return .{ .aliases = try self.sliceAliases(pattern, info, subj, body) };
        if (!pattern.isKind(.variant_pattern)) return .{};
        const vname = self.srcText(rig.variantPatternName(pattern));
        if (self.facts.node(.payloadBindings, pattern) == null) return .{};
        if (self.matchesErrorValue(info)) {
            var arm_info = info;
            arm_info.ty = self.typeOf(pattern) orelse info.ty;
            return .{ .aliases = try self.payloadAliases(pattern, arm_info, vname, .{ .expr = try self.errorFieldsText(pattern, info, subj) }, body) };
        }
        return .{ .aliases = try self.payloadAliases(pattern, info, vname, .{ .expr = try self.fmt("{s}.{f}", .{ subj, ident(vname) }) }, body) };
    }

    /// The elements of the slice, array, or List `subj` a slice pattern
    /// matches, as a Zig slice: a List's items, an array's elements
    /// through its address (`rig.elems`), a slice as it is.
    fn sliceItems(self: *Emitter, info: MatchInfo, subj: []const u8) Error![]const u8 {
        const ty = self.peelViews(info.ty orelse return self.unsupported(info.match, "a slice pattern of an untyped subject"));
        if (self.isListTy(ty)) return self.fmt("{s}.items()", .{subj});
        if (self.facts.types.get(ty) == .array) return self.fmt(rt(.elems) ++ "(&{s})", .{subj});
        return subj;
    }

    /// The bindings of slice pattern `pattern` that `used_in` uses (any,
    /// when `.nil`), read from `subj`, whose length its test proved: an
    /// element by its index from the start, or from the end after the
    /// rest, copied or by address (`lower.sliceBindsByAddress`), a
    /// String's bytes where it is; the rest, the elements between.
    fn sliceAliases(self: *Emitter, pattern: Sexp, info: MatchInfo, subj: []const u8, used_in: Sexp) Error![]const Alias {
        const elems = ir.SlicePattern.elems(pattern);
        const rest = rig.sliceRest(pattern);
        const items = try self.sliceItems(info, subj);
        const elem_ty = self.facts.layout(.slicePatternElem, info.ty.?);
        var out: std.ArrayList(Alias) = .empty;
        for (elems, 0..) |e, i| {
            const b = rig.sliceBinding(e);
            if (b != .src) continue;
            const local = self.usedPayloadLocal(b, used_in) orelse continue;
            if (e.isKind(.rest_pattern)) {
                const stored = try self.declare(local, self.srcText(b));
                try out.append(self.arena.allocator(), .{ .zig_name = stored.zig_name, .payload = try self.fmt(rt(.patRest) ++ "({s}, {d}, {d})", .{ items, i, elems.len - i - 1 }), .field = "" });
                continue;
            }
            const addr = try self.byAddress(b);
            const bytes = if (elem_ty) |t| if (local.ty) |bound| self.facts.layout(.viewsStringBytes, .{ t, bound }) else false else false;
            const back = rest != null and i > rest.?;
            const k = if (back) elems.len - i else i;
            const stored = try self.declare(payloadPointee(local, addr and !bytes), self.srcText(b));
            const read = try self.fmt("{s}({s}, {d}, {s}){s}", .{ if (addr) rt(.patElemPtr) else rt(.patElem), items, k, if (back) "true" else "false", if (bytes) ".bytes()" else "" });
            try out.append(self.arena.allocator(), .{ .zig_name = stored.zig_name, .payload = read, .field = "", .addr = addr });
        }
        return out.items;
    }

    /// A payload binding: `const zig_name = payload.field`, or of
    /// `payload` itself when `field` is empty (`&place` for the whole
    /// value of a `match !x`); `addr` takes the field's address, for a
    /// `match !x` binding that writes it: the binding points at the field.
    const Alias = struct { zig_name: []const u8, payload: []const u8, field: []const u8, addr: bool = false, bytes: bool = false, alts: ?AltFields = null, unwrap: bool = false };

    /// The field a binding of alternatives reads in each variant, by the
    /// tag an `inline` prong captures as `tag` (`altsProng`).
    /// `per_variant`: the payload is the subject itself, read through
    /// each variant (`{payload}.{variant}.{field}`), on a match that picks
    /// its arm first (`selectedAlts`).
    const AltFields = struct { tag: []const u8, reads: []const AltRead, enum_ty: TypeId, per_variant: bool = false };

    /// What one variant of alternatives that bind reads for a name
    /// (`altReads`): its field, the value inside it for `r?` (`unwrap`).
    const AltRead = struct { variant: []const u8, field: []const u8, unwrap: bool };

    /// A part a `match <x` arm of alternatives drops, of variant `variant`
    /// only: the prong's tag `tag` says which it took.
    const AltDrop = struct { tag: []const u8, variant: []const u8, expr: []const u8 };

    /// Whether payload binding `b`, of type `bound`, is the bytes of the
    /// String field it binds (`Facts.viewsStringBytes`).
    fn bindsStringBytes(self: *Emitter, b: Sexp, bound: ?TypeId) bool {
        const field = self.facts.node(.payloadFieldOf, b) orelse return false;
        return self.facts.layout(.viewsStringBytes, .{ field, bound orelse return false });
    }

    /// A part of a value a `match <x` arm owns: a field, or the whole
    /// payload or value.
    const OwnedPart = struct { expr: []const u8 };

    /// The prelude of a `match <x` arm: each part named by a binding the
    /// arm uses (in `used_in`, when given; `binds[i]` is `.nil` or `_`
    /// for none) becomes an owned
    /// local, dropped at the end of the arm unless moved; every other
    /// part is dropped at the end of the arm.
    fn ownedParts(self: *Emitter, binds: []const Sexp, parts: []const OwnedPart, used_in: Sexp) Error!Prelude {
        var owned: std.ArrayList(OwnedBinding) = .empty;
        var drops: std.ArrayList([]const u8) = .empty;
        const a = self.arena.allocator();
        for (binds, parts) |b, part| {
            const used = if (b == .src and !std.mem.eql(u8, self.srcText(b), "_")) self.usedPayloadLocal(b, used_in) else null;
            if (used) |l| {
                var local = l;
                if (local.kind != null) local.guard = self.resourceGuard(local.sym);
                const stored = try self.declare(local, self.srcText(b));
                try owned.append(a, .{ .local = stored.*, .expr = part.expr });
            } else try drops.append(a, part.expr);
        }
        return .{ .owned = owned.items, .drops = drops.items };
    }

    /// An owned local a `match <x` arm binds from a part of the value.
    const OwnedBinding = struct { local: Local, expr: []const u8 };

    /// Bindings a branch body starts with: payload field aliases,
    /// or the owning binding of `if expr as name`.
    const Prelude = struct {
        /// A line before the rest: the value a `match <x` arm takes.
        head: []const u8 = "",
        aliases: []const Alias = &.{},
        /// The parts of a consumed value a `match <x` arm binds, and the
        /// parts it drops at its end.
        owned: []const OwnedBinding = &.{},
        drops: []const []const u8 = &.{},
        alt_drops: []const AltDrop = &.{},
        optional: ?OptionalBinding = null,
        viewed: ?OptionalBinding = null,
        /// The error a `catch |err|` handler names, captured as `tmp`.
        err_capture: ?struct { zig_name: []const u8, tmp: []const u8, ty: TypeId, slot: ?[]const u8 = null } = null,
        /// The results `if f() as a, b` captures as `tmp`, which its names
        /// take (`emitResultsHead`).
        results: ?struct { cond: Sexp, tmp: []const u8 } = null,

        fn isEmpty(p: Prelude) bool {
            return p.head.len == 0 and p.aliases.len == 0 and p.owned.len == 0 and p.drops.len == 0 and p.alt_drops.len == 0 and p.optional == null and p.viewed == null and p.err_capture == null and p.results == null;
        }
    };

    /// A resource bound by `as`: captured as `tmp`, then owned by a local
    /// declared at the top of the body (or dropped at once for `as _`).
    /// `copy`: a viewed binding of a copy of the value inside, which the
    /// header captures by value (`Facts.copiesHeader`), held in a local.
    /// `value`: `tmp` holds the optional's payload itself, not a pointer to it.
    const OptionalBinding = struct { cond: Sexp, name: Sexp, tmp: []const u8, copy: bool = false, value: bool = false, viewed: ?TypeId = null };

    /// `payloadLocal` for a binding used in `used_in`, or anywhere when
    /// it is `.nil`.
    fn usedPayloadLocal(self: *Emitter, name_node: Sexp, used_in: Sexp) ?Local {
        const local = self.payloadLocal(name_node) orelse return null;
        if (used_in != .nil and !self.usesSymbol(used_in, local.sym)) return null;
        return local;
    }

    /// A payload binding local, viewing the scrutinee.
    fn payloadLocal(self: *Emitter, name_node: Sexp) ?Local {
        const sym = self.facts.node(.symbolOf, name_node) orelse return null;
        if (!self.facts.layout(.isUsed, sym)) return null;
        const ty = self.symType(sym);
        return .{ .sym = sym, .ty = ty, .kind = self.holdOf(sym) };
    }

    /// `|name| ` for a payload or catch-all binding that the body uses:
    /// `|*name| ` for one that views the matched value where it is.
    fn emitCapture(self: *Emitter, name_node: Sexp) Error!void {
        const local = self.payloadLocal(name_node) orelse return;
        const t = local.ty orelse return self.unsupported(name_node, "a catch-all binding of unknown type");
        const by_addr = try self.byAddress(name_node);
        // A value captured by address is held as a pointer to it; a view
        // held as a pointer is that pointer.
        const stored = try self.declare(payloadPointee(local, by_addr and !self.isPtrViewTy(t)), self.srcText(name_node));
        try self.w.print("|{s}{s}| ", .{ if (by_addr) "*" else "", stored.zig_name });
    }

    /// Where payload bindings read their fields: an expression, or a
    /// capture of `arm`'s named here.
    const PayloadAt = union(enum) { expr: []const u8, arm: Sexp };

    /// Bindings for a payload's fields that the arm uses (in `used_in`,
    /// when given), declared in the arm's scope, read from the payload
    /// `at` names. A `match !x` binding (`writes`) points at its field,
    /// unless the field is itself a view, which is bound as it is.
    fn payloadAliases(self: *Emitter, pattern: Sexp, info: MatchInfo, variant: []const u8, at: PayloadAt, used_in: Sexp) Error![]const Alias {
        const writes = info.mode == .write;
        const captures = self.facts.node(.payloadBindings, pattern) orelse &.{};
        const fields = self.variantPayload(info.ty.?, variant) orelse return self.unsupported(pattern, "this payload pattern");
        var out: std.ArrayList(Alias) = .empty;
        var payload: ?[]const u8 = switch (at) {
            .expr => |e| e,
            .arm => null,
        };
        // A capture is by address when a binding views or writes its
        // field, and a copy otherwise.
        var by_addr = writes;
        for (captures) |c| {
            if (self.usedPayloadLocal(c, used_in) == null) continue;
            if (try self.byAddress(c)) by_addr = true;
        }
        for (captures, fields, 0..) |c, f, i| {
            const local = self.usedPayloadLocal(c, used_in) orelse continue;
            const addr = try self.byAddress(c);
            const bytes = self.bindsStringBytes(c, local.ty);
            const stored = try self.declare(payloadPointee(local, addr and !bytes), self.srcText(c));
            if (payload == null) payload = try self.hiddenStorage(at.arm, .payload, if (by_addr) .pointer else .copy, .fresh);
            try out.append(self.arena.allocator(), .{ .zig_name = stored.zig_name, .payload = payload.?, .field = f.name, .addr = addr, .bytes = bytes, .unwrap = self.unwraps(pattern, i) });
        }
        return out.items;
    }

    /// A payload binding `local` bound by address (`addr`) holds a pointer
    /// to the field, also when its type is the field's own (a type
    /// parameter's value read in place): reading it reads the field.
    fn payloadPointee(local: Local, addr: bool) Local {
        var l = local;
        if (addr) l.is_ptr = true;
        return l;
    }

    fn emitPrelude(self: *Emitter, prelude: Prelude) Error!void {
        if (prelude.head.len > 0) try self.line("{s}", .{prelude.head});
        for (prelude.aliases) |a| {
            if (a.alts) |alts| {
                // Each instance of the `inline` prong reads its own
                // variant's field: Zig analyzes only the tag's prong.
                try self.line("const {s} = {s};", .{ a.zig_name, try self.altSwitch(alts, a.payload, a.addr, a.bytes) });
            } else if (a.field.len == 0) {
                try self.line("const {s} = {s};", .{ a.zig_name, a.payload });
            } else try self.line("const {s} = {s};", .{ a.zig_name, try self.fieldRead(a.payload, a.field, a.addr, a.bytes, a.unwrap) });
        }
        // Zig writes a deferred call again at each exit: the part goes by
        // address, never by value (`rig.discardAt`).
        for (prelude.drops) |d| try self.line("defer " ++ rt(.discardAt) ++ "(&{s});", .{d});
        for (prelude.alt_drops) |d| try self.line("defer if ({s} == .{f}) " ++ rt(.discardAt) ++ "(&{s});", .{ d.tag, ident(d.variant), d.expr });
        for (prelude.owned) |o| {
            const is_var = self.ownedIsVar(o.local);
            try self.line("{s} {s} = {s};", .{ if (is_var) "var" else "const", o.local.zig_name, o.expr });
            if (o.local.guard != .none) {
                try self.writeIndent(self.indent);
                try self.emitGuard(&o.local);
                try self.w.writeAll("\n");
            } else if (is_var) try self.line("_ = &{s};", .{o.local.zig_name});
        }
        if (prelude.optional) |o| try self.bindOptionalResource(o);
        if (prelude.viewed) |o| try self.bindOptionalView(o);
        // The callee's set: `anyerror` for a `T!`, the set a `T!E` names.
        if (prelude.err_capture) |c| {
            try self.writeIndent(self.indent);
            try self.w.print("const {s}: ", .{c.zig_name});
            try self.emitTypeTy(c.ty);
            // An error that carries fields is its code and its slot's
            // fields, which the binding now owns.
            if (c.slot) |slot| {
                try self.w.print(" = " ++ rt(.ErrorValue) ++ ".taken({s}, &{s});\n", .{ c.tmp, slot });
            } else if (self.isErrorValueTy(c.ty)) {
                try self.w.print(" = " ++ rt(.ErrorValue) ++ ".taken({s}, &" ++ rt(.no_error_data) ++ ");\n", .{c.tmp});
            } else try self.w.print(" = {s};\n", .{c.tmp});
        }
        if (prelude.results) |r| try self.bindResults(r.cond, r.tmp);
    }

    /// `(f()) |__rig_res_N| ` for `if f() as a, b`: the results are
    /// captured, and the prelude has each name take its own
    /// (`bindResults`).
    fn emitResultsHead(self: *Emitter, cond: Sexp) Error!Prelude {
        try self.w.writeAll("(");
        try self.emitHeader(ir.AsResults.value(cond));
        try self.w.writeAll(") ");
        const tmp = try self.hiddenStorage(cond, .results, .owned, .next);
        try self.w.print("|{s}| ", .{tmp});
        return .{ .results = .{ .cond = cond, .tmp = tmp } };
    }

    /// The names of `if f() as a, b` take their results, captured as
    /// `tmp`, each as the binding `a = e` it is. A result `_` discards
    /// owns nothing (sema rejects one that does), so nothing is dropped
    /// here.
    fn bindResults(self: *Emitter, cond: Sexp, tmp: []const u8) Error!void {
        const names = ir.AsResults.names(cond).items();
        const saved = self.part_name;
        defer self.part_name = saved;
        for (names) |n| {
            if (n.isKind(.set)) break;
        } else try self.line("_ = {s};", .{tmp});
        for (names, 0..) |n, j| {
            if (!n.isKind(.set)) continue;
            self.part_name = try self.fmt("{s}[{d}]", .{ tmp, j });
            try self.writeIndent(self.indent);
            try self.emitSet(n);
            try self.w.writeAll("\n");
        }
    }

    /// `(expr) |capture| ` for `if expr as name` / `while expr as name`.
    /// Plain data is captured under the binding's name; a resource is
    /// captured as a temporary that the returned prelude hands to an
    /// owning local inside the body.
    fn emitOptionalHead(self: *Emitter, cond: Sexp) Error!Prelude {
        const name = ir.As.name(cond);
        const value = ir.As.value(cond);
        const sym = self.facts.node(.symbolOf, name);
        // The header binds a copy of a value with temporaries that reaches
        // no place (`copiesHeader`); a place it reaches, the place's own.
        const owns = value.isKind(.move) or ((try self.answers(value)).hands == .made and !self.facts.layout(.isReadOrWriteView, self.typeOf(value) orelse return self.unsupported(value, "an untyped `as` value")));
        const copies = !owns and self.facts.node(.copiesHeader, cond);
        const points = self.headerPoints(value);
        // An optional that goes through the helpers is tested as the Zig
        // optional `rig.some` gives, and captured by address through
        // `rig.somePtr`.
        const routed = self.routedOptional(self.typeOf(value));
        // A place, or a part of a value the `if` holds, is bound where it
        // stands, as `if ?o as x` binds it (`Header`).
        if (self.facts.node(.headerOf, cond) != null) {
            try self.w.writeAll(if (routed) "(" ++ rt(.somePtr) ++ "(" else "(");
            if (points) {
                try self.emitSubjectPtr(value, false);
                if (!routed) try self.w.writeAll(".*");
            } else {
                if (routed) try self.w.writeAll("&(");
                try self.emitBare(value);
                if (routed) try self.w.writeAll(")");
            }
            try self.w.writeAll(if (routed) ")) " else ") ");
            if (sym == null or !self.facts.layout(.isUsed, sym.?)) {
                try self.w.writeAll("|_| ");
                return .{};
            }
            const tmp = try self.hiddenStorage(cond, .as_value, .pointer, .next);
            try self.w.print("|{s}{s}| ", .{ if (routed) "" else "*", tmp });
            return .{ .viewed = .{ .cond = cond, .name = name, .tmp = tmp } };
        }
        // Over a generic view of an optional (`rig.ReadView`), the value
        // inside is opened through `rig.someViewed`, and the binding
        // points at it (`rig.someViewedPtr`): where it stands when the
        // view is a pointer, else in the capture, a copy that owns
        // nothing. A view of the binding then views the optional's value.
        if (try self.viewsOptionalValue(value)) if (self.genericReadView(self.typeOf(value) orelse return self.unsupported(value, "an untyped `as` value"))) |viewed| {
            try self.w.writeAll("(" ++ rt(.someViewed) ++ "(");
            try self.emitTypeTy(viewed);
            try self.w.writeAll(", ");
            const h = try self.openHeader(value);
            try self.emitWriteViewPtr(value);
            try self.closeHeader(h);
            try self.w.writeAll(")) ");
            if (sym == null or !self.facts.layout(.isUsed, sym.?)) {
                try self.w.writeAll("|_| ");
                return .{};
            }
            const tmp = try self.hiddenStorage(cond, .as_value, .pointer, .next);
            try self.w.print("|{s}| ", .{tmp});
            return .{ .viewed = .{ .cond = cond, .name = name, .tmp = tmp, .viewed = viewed } };
        };
        // Over a view of an optional, a viewed binding points into it.
        if ((try self.viewsOptionalValue(value)) and copies) {
            // A view of a temporary the header drops: the optional is
            // read inside the header, and the binding views a copy of the
            // value inside, which the ownership checker lets nothing use
            // past the header.
            try self.w.writeAll(if (routed) "(" ++ rt(.some) ++ "(" else "(");
            const h = try self.openHeader(value);
            try self.w.writeAll("(");
            try self.emitBare(value);
            try self.w.writeAll(").*");
            try self.closeHeader(h);
            try self.w.writeAll(if (routed) ")) " else ") ");
            if (sym == null or !self.facts.layout(.isUsed, sym.?)) {
                try self.w.writeAll("|_| ");
                return .{};
            }
            const tmp = try self.hiddenStorage(cond, .as_value, .copy, .next);
            try self.w.print("|{s}| ", .{tmp});
            return .{ .viewed = .{ .cond = cond, .name = name, .tmp = tmp, .copy = true } };
        }
        if (try self.viewsOptionalValue(value)) {
            // A name holding a view is emitted as the place it points to.
            // `o` and `<o` of a name holding the view are the place, and
            // `?o` of an optional's place is that place, as `if o as x`
            // reads it.
            const place = if (value.isKind(.read)) ir.Read.operand(value) else value;
            const named = place == .src or (value.isKind(.move) and ir.Move.operand(value) == .src) or
                (value.isKind(.read) and (place.isKind(.member) or place.isKind(.index)) and !self.facts.layout(.isReadOrWriteView, self.typeOf(place) orelse return self.unsupported(value, "an untyped `as` value")));
            if (points) {
                // A place reached through temporaries is viewed where it is.
                try self.w.writeAll(if (routed) "(" ++ rt(.somePtr) ++ "(" else "(");
                try self.emitSubjectPtr(value, false);
                try self.w.writeAll(if (routed) ")) " else ".*) ");
            } else if (named) {
                try self.w.writeAll(if (routed) "(" ++ rt(.somePtr) ++ "(&(" else "(");
                try self.emitBare(place);
                try self.w.writeAll(if (routed) "))) " else ") ");
            } else {
                // Any other view, a field's or an element's included, is
                // read through the pointer it is, once.
                try self.w.writeAll(if (routed) "(" ++ rt(.somePtr) ++ "(" else "((");
                try self.emitWriteViewPtr(value);
                try self.w.writeAll(if (routed) ")) " else ").*) ");
            }
            if (sym == null or !self.facts.layout(.isUsed, sym.?)) {
                try self.w.writeAll("|_| ");
                return .{};
            }
            const tmp = try self.hiddenStorage(cond, .as_value, .pointer, .next);
            try self.w.print("|{s}{s}| ", .{ if (routed) "" else "*", tmp });
            return .{ .viewed = .{ .cond = cond, .name = name, .tmp = tmp } };
        }
        try self.w.writeAll(if (routed) "(" ++ rt(.some) ++ "(" else "(");
        if (points) {
            try self.emitSubjectPtr(value, false);
            try self.w.writeAll(".*");
        } else {
            // An optional built of constants is tested at run time, and
            // so is the value inside it.
            const fixed = self.isScalarPart(value) and isZigComptimeIn(self, value, 0);
            try self.openFixed(fixed, value);
            try self.emitHeader(value);
            try self.closeFixed(fixed, value);
        }
        try self.w.writeAll(if (routed) ")) " else ") ");
        // `as _` binds no symbol; a resource inside is dropped at once.
        const ty: ?TypeId = if (sym) |s| self.symType(s) else if (self.typeOf(value)) |t| switch (self.facts.types.get(self.peelViews(t))) {
            .optional => |inner| inner,
            else => null,
        } else null;
        if (if (self.varOf(cond, .as_value)) |st| st.by == .owned else false) {
            const tmp = try self.hiddenStorage(cond, .as_value, .owned, .next);
            try self.w.print("|{s}| ", .{tmp});
            return .{ .optional = .{ .cond = cond, .name = if (sym != null) name else .nil, .tmp = tmp } };
        }
        if (sym == null or !self.facts.layout(.isUsed, sym.?)) {
            try self.w.writeAll("|_| ");
        } else if ((try self.answers(cond)).binds_string_bytes) {
            const tmp = try self.hiddenStorage(cond, .as_value, .pointer, .next);
            try self.w.print("|{s}| ", .{tmp});
            return .{ .viewed = .{ .cond = cond, .name = name, .tmp = tmp, .value = true } };
        } else {
            // A read binding of a write view to a value read by copy holds
            // the write view, a pointer to that value
            // (`lower.throughWrite`).
            const through = (try self.answers(cond)).through_write;
            const local = try self.declare(.{ .sym = sym.?, .ty = ty, .is_ptr = through == .value }, self.srcText(name));
            try self.w.print("|{s}| ", .{local.zig_name});
        }
        return .{};
    }

    /// `lower.viewsOptionalValue`.
    fn viewsOptionalValue(self: *Emitter, value: Sexp) Error!bool {
        return (try self.answers(value)).views_optional_value;
    }

    /// A view bound by `as`: `tmp` points at the value inside the
    /// optional, and the binding is declared from it at the top of the body.
    fn bindOptionalView(self: *Emitter, o: OptionalBinding) Error!void {
        const sym = self.facts.node(.symbolOf, o.name).?;
        const ty = self.symType(sym).?;
        const local = try self.declare(.{ .sym = sym, .ty = ty }, self.srcText(o.name));
        // A read binding of a write view inside the optional is the read
        // view of what it views: the write view itself, or the value it
        // points at, copied out (`lower.throughWrite`).
        const through = (try self.answers(o.cond)).through_write;
        // A binding of the String inside, or of the String a write view inside
        // points at, is its bytes.
        const inner = self.optionalInner(ir.As.value(o.cond));
        const bytes = if (inner) |i| self.facts.layout(.viewsStringBytes, .{ i, ty }) else false;
        const through_ptr = bytes and self.facts.types.get(inner.?) == .write_view and !o.value;
        // Over a generic view, the binding points at the value inside.
        if (o.viewed) |viewed| {
            local.is_ptr = true;
            return self.line("const {s} = " ++ rt(.someViewedPtr) ++ "({s}, &{s});", .{ local.zig_name, try self.typeText(viewed), o.tmp });
        }
        if (o.copy) {
            const copy = try self.hiddenStorage(o.cond, .as_copy, .copy, .{ .copy_of = o.tmp });
            try self.line("var {s} = {s};", .{ copy, o.tmp });
            try self.poisonAtExit(copy);
            if (bytes) return self.line("const {s} = {s}{s}.bytes();", .{ local.zig_name, copy, if (through_ptr) ".*" else "" });
            if (through) |t| return self.line("const {s} = {s}{s};", .{ local.zig_name, copy, if (t == .value) ".*" else "" });
            return self.line("const {s} = &{s};", .{ local.zig_name, copy });
        }
        if (bytes) return self.line("const {s} = {s}{s}.bytes();", .{ local.zig_name, o.tmp, if (through_ptr) ".*" else "" });
        if (through) |t| return self.line("const {s} = {s}.*{s};", .{ local.zig_name, o.tmp, if (t == .value) ".*" else "" });
        try self.line("const {s} = {s}{s};", .{ local.zig_name, o.tmp, if (local.is_ptr) "" else ".*" });
    }

    /// Whether the owned binding `local`, a resource an `as`, `match`,
    /// or loop binding took, is a Zig `var`: when its drop takes it by
    /// address (a value or an optional), or when it is written through
    /// (`SymbolFlags.written`: given a write view, or a field of it assigned),
    /// which a handle viewed as itself (`!*T`) is too.
    fn ownedIsVar(self: *Emitter, local: Local) bool {
        return local.kind == .value or local.kind == .optional or self.facts.symbols.items[local.sym].flags.written;
    }

    /// The type inside the optional `value` gives, through any views.
    fn optionalInner(self: *Emitter, value: Sexp) ?TypeId {
        const t = self.typeOf(value) orelse return null;
        return switch (self.facts.types.get(self.peelViews(t))) {
            .optional => |inner| inner,
            else => null,
        };
    }

    /// The owning local of a resource bound by `as`, dropped at the end
    /// of the body unless it is moved out.
    fn bindOptionalResource(self: *Emitter, o: OptionalBinding) Error!void {
        if (o.name == .nil) return self.line(rt(.discard) ++ "({s});", .{o.tmp});
        const sym = self.facts.node(.symbolOf, o.name).?;
        const ty = self.symType(sym).?;
        const kind = self.holdOf(sym) orelse return self.unsupported(o.name, "an owned `as` binding that holds nothing");
        const local = try self.declare(.{
            .sym = sym,
            .ty = ty,
            .kind = kind,
            .guard = self.resourceGuard(sym),
        }, self.srcText(o.name));
        const is_var = self.ownedIsVar(local.*);
        try self.line("{s} {s} = {s};", .{ if (is_var) "var" else "const", local.zig_name, o.tmp });
        try self.writeIndent(self.indent);
        try self.emitGuard(local);
        try self.w.writeAll("\n");
    }

    // =========================================================================
    // Expressions
    // =========================================================================

    fn emitExpr(self: *Emitter, sexp: Sexp) Error!void {
        return self.emitValue(sexp, false);
    }

    /// An expression in a delimited position: no outer parentheses.
    fn emitBare(self: *Emitter, sexp: Sexp) Error!void {
        self.bare = true;
        return self.emitValue(sexp, false);
    }

    /// Emit an expression. With `tail`, the expression's value leaves
    /// its scope (return, break value): resource bindings in tail
    /// position are moved out.
    fn emitValue(self: *Emitter, sexp: Sexp, tail: bool) Error!void {
        return self.emitValueWant(sexp, tail, false);
    }

    /// `emitValue`; with `want_ptr`, as the pointer the value yields, even
    /// where its context reads through it (`emitDeref`).
    fn emitValueWant(self: *Emitter, sexp: Sexp, tail: bool, want_ptr: bool) Error!void {
        // The coercions the LIR makes of the value here, outermost first:
        // each not yet made is written around the value, which is
        // written inside it.
        var view: ?facts.View = null;
        var deref = false;
        var chain = self.coercionsAt(sexp);
        while (chain.next()) |c| switch (c) {
            // A scalar beside a vector stands for every lane: Zig splats
            // only where it is told to, and the vector is a run-time value
            // (`writeVectorOpen`).
            .splat => |vt| if (!self.made(sexp, .splat)) {
                const saved = self.making(sexp, .splat);
                defer self.coercing = saved;
                try self.writeVectorOpen(vt);
                try self.w.writeAll("@splat(");
                try self.emitBare(sexp);
                return self.w.writeAll(")))");
            },
            // An argument given as a duration form (`sema.Duration`): a
            // number of its unit, which becomes the `Duration` its
            // parameter takes or an `Int` of nanoseconds, or a `Duration`
            // whose nanoseconds an `Int` parameter takes.
            .duration => |d| if (!self.made(sexp, .duration)) {
                const saved = self.making(sexp, .duration);
                defer self.coercing = saved;
                if (d.unit_ns == 0) {
                    try self.w.writeAll(rt(.durationNs) ++ "(");
                    self.bare = true;
                    try self.emitValueWant(sexp, false, want_ptr);
                    return self.w.writeAll(")");
                }
                if (d.opt != facts.type_invalid) try self.w.print(rt(.pack) ++ "({s}, ", .{try self.typeText(d.opt)});
                if (d.how == .folded) try self.w.writeAll("(");
                try self.w.writeAll(if (d.float) rt(.durationFloat) ++ "(" else rt(.durationInt) ++ "(");
                if (d.part) try self.w.writeAll("i128") else if (d.ty == facts.type_invalid) try self.w.writeAll("i64") else try self.emitTypeTy(d.ty);
                try self.w.writeAll(", ");
                self.bare = true;
                try self.emitValueWant(sexp, false, want_ptr);
                try self.w.print(", {d}", .{d.unit_ns});
                try self.writeDurationHow(d.how, d.float);
                try self.w.writeAll(")");
                try self.writeFoldBreak(d.how, sexp);
                if (d.opt != facts.type_invalid) try self.w.writeAll(")");
                return;
            },
            // A box moved into a box of an API object keeps its
            // allocation, its value's type erased (`sema.Erasure`):
            // `rig.ApiBox(T).of(Square, b, __rig_table_Shape_of(Square, W,
            // .box))`, allocating nothing; a counted handle moved into a
            // `*{A}` keeps its allocation and its count,
            // `rig.ApiShared(T).of(h, __rig_table_Shape_of(Square, W,
            // .counted))`.
            .erase => |e| if (!self.made(sexp, .erase)) {
                const saved = self.making(sexp, .erase);
                defer self.coercing = saved;
                const ty = try self.typeText(e.from);
                try self.emitTypeTy(e.view);
                try self.w.writeAll(if (e.optional) ".ofSome(" else ".of(");
                if (e.form == .box) try self.w.print("{s}, ", .{ty});
                try self.emitValueWant(sexp, tail, want_ptr);
                try self.w.writeAll(", ");
                try self.writeTableName(e.api);
                try self.w.print("_of({s}, ", .{ty});
                try self.writeWitness(e.witness);
                return self.w.print(", .{s}))", .{@tagName(e.holding)});
            },
            // An error value the function fails with, held rather than
            // made here, sends its fields through the caller's slot.
            .fail => if (!self.made(sexp, .fail)) {
                const saved = self.making(sexp, .fail);
                defer self.coercing = saved;
                try self.w.print("@errorCast(" ++ rt(.failValue) ++ "({s}, ", .{self.fun.out_name});
                try self.emitValueWant(sexp, tail, want_ptr);
                return self.w.writeAll("))");
            },
            // A `T` or `none` that becomes an optional going through the
            // helpers is packed into it; where its context takes the
            // pointer, the pointer is (a view in `rig.Opt(rig.ReadView(T))`).
            .lift => |lift| if (!self.made(sexp, .lift)) {
                if (!want_ptr) return self.emitLift(sexp, lift, tail);
                if (self.packsOptional(lift.into)) {
                    const saved = self.making(sexp, .lift);
                    defer self.coercing = saved;
                    const opened = try self.openPacks(lift.into, facts.liftLevels(self.facts.types, lift));
                    try self.emitValueWant(sexp, tail, true);
                    for (0..opened) |_| try self.w.writeAll(")");
                    return;
                }
            },
            // An error of a set without fields where one that carries
            // fields goes: a `rig.ErrorValue` of its code and none (inside
            // the optional it is lifted into).
            .widen => if (!self.made(sexp, .widen)) {
                const saved = self.making(sexp, .widen);
                defer self.coercing = saved;
                try self.w.writeAll(rt(.ErrorValue) ++ ".of(");
                try self.emitValueWant(sexp, tail, want_ptr);
                return self.w.writeAll(", .{})");
            },
            .view => |v| if (!self.made(sexp, .view)) {
                view = v;
            },
            .deref => deref = true,
        };
        if (self.in_const and !want_ptr and !self.made(sexp, .lift)) if (self.facts.node(.liftOf, sexp)) |lift| return self.emitLift(sexp, lift, tail);
        // A part of the value whose use is known has that use; any other
        // value has the use its own context recorded.
        const saved_use = self.use;
        const saved_use_node = self.use_node;
        defer {
            self.use = saved_use;
            self.use_node = saved_use_node;
        }
        if (!try self.partOfUse(sexp)) self.use = self.facts.node(.useOf, sexp);
        self.use_node = sexp;
        const bare = self.bare;
        self.bare = false;
        // An owning temporary is kept in its statement's slot, which
        // drops it at the statement's end.
        // A bare value is viewed around its temporary's slot, as `?e`
        // views it.
        if (view) |v| if (v.implicit) return self.emitView(sexp, v, tail, want_ptr);
        // (An argument hoisted before its call was kept there: its name
        // holds the kept value.)
        if (self.dropsTemp(sexp) and !self.made(sexp, .keep) and self.hoistedOf(sexp) == null) {
            const slot = self.tempSlot(sexp) orelse return self.unsupported(sexp, "a temporary outside a statement");
            const saved = self.making(sexp, .keep);
            const saved_ptr = self.ptr_tail;
            defer {
                self.coercing = saved;
                self.ptr_tail = saved_ptr;
            }
            // The slot holds the value: a view of it, the pointer a write
            // view wants, is taken from the slot (`rig.keep`'s result).
            self.ptr_tail = false;
            // A flattened temporary's value goes into its slot ahead of
            // the statement, which reads the slot.
            if (slot.pre) |pre| {
                // The value is written apart first: a flattened temporary
                // inside it goes ahead of it.
                var value: Writer.Allocating = .init(self.arena.allocator());
                const saved_w = self.w;
                self.w = &value.writer;
                const buffer = self.varOf(sexp, .temp).?.by == .buffer;
                if (buffer) try self.emitPrintArgs(&.{sexp}, .{}) else {
                    self.bare = true;
                    try self.emitValue(sexp, tail);
                }
                self.w = saved_w;
                try pre.print("{s}{s}{s}{s}; {s}_live = true; ", .{ slot.name, if (buffer) ".fill(" else " = ", value.written(), if (buffer) ")" else "", slot.name });
                return self.w.writeAll(slot.name);
            }
            // A template's text is written into its slot's buffer.
            if (self.varOf(sexp, .temp).?.by == .buffer) {
                try self.w.print(rt(.TextBuf) ++ ".keep(&{s}, &{s}_live, ", .{ slot.name, slot.name });
                try self.emitPrintArgs(&.{sexp}, .{});
                return self.w.writeAll(").*");
            }
            try self.w.print(rt(.keep) ++ "(&{s}, &{s}_live, ", .{ slot.name, slot.name });
            self.bare = true;
            try self.emitValue(sexp, tail);
            return self.w.writeAll(").*");
        }
        // A temporary holds the value its context reads (`hoist`).
        if (self.hoistedOf(sexp)) |h| {
            if (h.flag.len > 0) return self.w.print(rt(.take) ++ "(&{s}, {s})", .{ h.flag, h.name });
            return self.w.print("{s}{s}", .{ h.name, if (h.ptr) ".*" else "" });
        }
        if (view) |v| {
            if (!v.has(.read_only)) return self.emitView(sexp, v, tail, false);
            // A `!{Shape}` passed on to read: the read view it makes, also
            // where an optional of one goes, which Zig lifts it into.
            const saved = self.making(sexp, .view);
            defer self.coercing = saved;
            try self.w.writeAll("(");
            try self.emitValue(sexp, tail);
            return self.w.writeAll(").read()");
        }
        if (!want_ptr and deref) return self.emitDeref(sexp);
        const literal_ty = self.literal_ty;
        self.literal_ty = null;
        defer self.literal_ty = literal_ty;
        switch (sexp) {
            .src => if (literal_ty != null and isNumberText(self.srcText(sexp))) {
                try self.writeTypedNumber(literal_ty.?, self.srcText(sexp));
            } else try self.emitName(sexp, tail),
            .list => try self.emitList(sexp, tail, bare, literal_ty),
            else => return self.unsupported(sexp, "this expression"),
        }
    }

    /// The coercions the LIR makes of `sexp` where it is being written:
    /// where it stands, or, for a value held in a var first that is not
    /// held yet, where that var is written (`lower.Module.chainOf`).
    fn coercionsAt(self: *Emitter, sexp: Sexp) facts.Lowered.Chain {
        return self.lowered.?.chainOf(sexp, self.hoistedOf(sexp) == null);
    }

    /// Whether coercion `k` of `sexp` is made around the point being
    /// written.
    fn made(self: *Emitter, sexp: Sexp, k: Coerce) bool {
        return sameNode(sexp, self.coercing.node) and self.coercing.made.contains(k);
    }

    /// Coercion `k` of `sexp` is made around what is written next; returns
    /// what to restore when it is written.
    fn making(self: *Emitter, sexp: Sexp, k: Coerce) @TypeOf(self.coercing) {
        const saved = self.coercing;
        if (!sameNode(sexp, self.coercing.node)) self.coercing = .{ .node = sexp };
        self.coercing.made.insert(k);
        return saved;
    }

    /// The view the LIR makes of `e` where it is being written, unless it
    /// is made around this point.
    fn viewAt(self: *Emitter, e: Sexp) ?facts.View {
        if (self.made(e, .view)) return null;
        var chain = self.coercionsAt(e);
        while (chain.next()) |c| if (c == .view) return c.view;
        return null;
    }

    /// `sexp`, viewed where a view of another type is expected, as the rows
    /// of the view table make it (`SemContext.viewOf`).
    fn emitView(self: *Emitter, sexp: Sexp, view: facts.View, tail: bool, as_ptr: bool) Error!void {
        const saved = self.making(sexp, .view);
        defer self.coercing = saved;
        if (view.callable()) |fn_ty| {
            // A bare stack closure is viewed as `?f` views it.
            if (view.implicit and sexp == .src) if (self.localOf(sexp)) |local| if (local.stack_closure) return self.emitFnRef(sexp, fn_ty);
            return self.emitViewedCallable(sexp, fn_ty);
        }
        const rows = view.steps();
        var first: facts.ViewStep = .lift;
        for (rows) |r| if (r != .lift) {
            first = r;
            break;
        };
        // What the view starts from: the value written `?x` or `!x` here,
        // the bare value viewed as `?x` would be, or the view `sexp` already
        // is, which is a pointer to its value or (a scalar's or a view's)
        // a copy of it.
        const written = sexp.isKind(.read) or sexp.isKind(.write);
        const lifted: ?TypeId = if (rows.len == 0) view.ty else switch (self.facts.types.get(view.ty)) {
            .optional => |inner| if (first == .lift and self.isPtrViewTy(inner) and !self.routesPayload(inner)) inner else null,
            else => null,
        };
        if (view.implicit) if (lifted) |viewed| {
            // `?x` where a `?T` or a `(?T)?` is expected: the address of
            // `x`, or a copy of a scalar or a view.
            if (!self.isPtrViewTy(viewed)) {
                self.bare = true;
                return self.emitValue(sexp, false);
            }
            return self.emitReadView(sexp, self.genericReadView(viewed) != null);
        };
        var buf: Writer.Allocating = .init(self.arena.allocator());
        var at: ViewAt = .{ .text = "", .ptr = true };
        var from: TypeId = facts.type_invalid;
        {
            const saved_w = self.w;
            self.w = &buf.writer;
            defer self.w = saved_w;
            if (first == .erase and !(written or view.implicit)) {
                // A view `sexp` holds, erased as it is: the pointer it
                // holds, or the value a view held as a copy is.
                at.ptr = self.isPtrViewExpr(sexp);
                if (at.ptr) try self.emitWriteViewPtr(sexp) else {
                    self.bare = true;
                    try self.emitValue(sexp, false);
                }
                from = self.facts.layout(.unwrapViews, self.typeOf(sexp) orelse return self.unsupported(sexp, "an untyped view"));
            } else if (!(written or view.implicit) or (written and first == .unbox and !view.has(.text))) {
                from = self.facts.layout(.unwrapViews, self.typeOf(sexp) orelse return self.unsupported(sexp, "an untyped view"));
                at.ptr = written or self.isPtrViewExpr(sexp);
                // A view held as a pointer is viewed from the pointer it
                // holds, in any position, so each row reaches through it
                // (an array's elements are its address); a List's items
                // are read through the value as well.
                const list = first == .elems and self.facts.types.get(from) == .parameterized_nominal;
                try self.w.writeAll("(");
                if (at.ptr and !written and !list) try self.emitWriteViewPtr(sexp) else {
                    self.bare = true;
                    try self.emitValue(sexp, tail and !written);
                }
                try self.w.writeAll(")");
            } else {
                const operand = if (written) ir.get(sexp, .operand) else sexp;
                from = self.facts.layout(.unwrapViews, self.typeOf(operand) orelse return self.unsupported(sexp, "an untyped view"));
                const list = self.facts.types.get(from) == .parameterized_nominal;
                if (view.has(.text)) {
                    try self.emitExpr(operand);
                    at.ptr = false;
                } else if (first == .handle or first == .optional or (first == .elems and list)) {
                    try self.emitMemberBase(operand, self.typeOf(operand));
                    at.ptr = false;
                } else if (first == .code) {
                    // A code: its value, whose error value `rig.codeView`
                    // reaches.
                    self.bare = true;
                    try self.emitValue(operand, false);
                    at.ptr = false;
                } else if (first == .erase and operand == .src and isNumberText(self.srcText(operand))) {
                    // A number viewed where it is written, held by Zig, typed.
                    const e = self.facts.node(.erasureOf, sexp) orelse return self.unsupported(sexp, "an API object no check recorded");
                    try self.w.writeAll("&");
                    try self.writeTypedNumber(e.from, self.srcText(operand));
                } else {
                    const saved_read = self.read_place;
                    defer self.read_place = saved_read;
                    self.read_place = !sexp.isKind(.write);
                    const unbox = first == .unbox;
                    if (unbox) try self.w.writeAll("(");
                    try self.emitAddressOf(operand);
                    if (unbox) try self.w.writeAll(")");
                }
            }
        }
        at.text = buf.written();
        return self.w.writeAll(try self.viewChain(sexp, at, from, rows, view.ty, as_ptr));
    }

    /// A value a view reaches, as Zig text: a pointer to it (`ptr`), or
    /// the value itself, whose fields and methods Zig reaches the same.
    const ViewAt = struct { text: []const u8, ptr: bool };

    /// The API object the value `at`, of type `from`, is erased to
    /// (`sema.Erasure`): its address, or that of the copy it views, and
    /// its type's table, `rig.ApiView(__rig_table_Shape){ .ptr = &sq, .vt
    /// = __rig_table_Shape_of(Square, __rig_impl_Shape_Square) }`.
    fn erasedObject(self: *Emitter, node: Sexp, at: ViewAt) Error![]const u8 {
        const e = self.facts.node(.erasureOf, node) orelse return self.unsupported(node, "an API object no check recorded");
        const ty = try self.typeText(e.from);
        var ptr = if (at.ptr) at.text else try self.fmt("&{s}", .{at.text});
        if (e.copy) {
            const slot = self.erasedSlot(node) orelse return self.unsupported(node, "an API object's copy without its slot");
            // The value the view held views: a generic read view's, read
            // as `rig.ReadView` holds it.
            const value = if (self.facts.types.get(e.from) == .type_var)
                try self.fmt(rt(.viewed) ++ "({s}, {s})", .{ ty, at.text })
            else if (at.ptr) try self.fmt("{s}.*", .{at.text}) else at.text;
            ptr = try self.fmt(rt(.erasedCopy) ++ "({s}, &{s}, {s})", .{ ty, slot, value });
        }
        var buf: Writer.Allocating = .init(self.arena.allocator());
        const saved = self.w;
        self.w = &buf.writer;
        defer self.w = saved;
        try self.emitTypeTy(e.view);
        try self.w.print("{{ .ptr = {s}, .vt = ", .{ptr});
        try self.writeTableName(e.api);
        try self.w.print("_of({s}, ", .{ty});
        try self.writeWitness(e.witness);
        try self.w.writeAll(", .box) }");
        return buf.written();
    }

    /// The Zig type `ty` is, as text.
    fn typeText(self: *Emitter, ty: TypeId) Error![]const u8 {
        var buf: Writer.Allocating = .init(self.arena.allocator());
        const saved = self.w;
        self.w = &buf.writer;
        defer self.w = saved;
        try self.emitTypeTy(ty);
        return buf.written();
    }

    /// The view the view table's `rows` make of the value `at`, of type
    /// `from`, where a `view` is expected (`emitView`), for the view
    /// `node`.
    fn viewChain(self: *Emitter, node: Sexp, start: ViewAt, start_from: TypeId, rows: []const facts.ViewStep, start_view: TypeId, as_ptr: bool) Error![]const u8 {
        // Each `.lift` row makes the view an optional's payload, which Zig
        // lifts into a `?T` on its own; one that goes through the helpers
        // (a view of a one-word object, `rig.WordOpt`) is packed into it.
        // The rows past an `.optional` one are its payload's own.
        var packs: std.ArrayList(TypeId) = .empty;
        var view = start_view;
        for (rows) |row| switch (row) {
            .lift => {
                const inner = self.facts.types.get(view).optional;
                if (self.routesPayload(inner)) try packs.append(self.arena.allocator(), view);
                view = inner;
            },
            .optional => break,
            else => {},
        };
        // A packed view is the payload `rig.ReadView(T)` holds: the view
        // itself (`rig.readView`), never the pointer its context takes.
        var text = try self.viewChainRows(node, start, start_from, rows, start_view, as_ptr and packs.items.len == 0);
        var i = packs.items.len;
        while (i > 0) {
            i -= 1;
            text = try self.fmt(rt(.pack) ++ "({s}, {s})", .{ try self.typeText(packs.items[i]), text });
        }
        return text;
    }

    fn viewChainRows(self: *Emitter, node: Sexp, start: ViewAt, start_from: TypeId, rows: []const facts.ViewStep, start_view: TypeId, as_ptr: bool) Error![]const u8 {
        const types = self.facts.types;
        var at = start;
        var from = start_from;
        var view = start_view;
        for (rows, 0..) |row, i| switch (row) {
            .lift => view = types.get(view).optional,
            .unbox => {
                // A box of an API object gives the view of it the table
                // reaches, `b.read()` or `b.write()`.
                if (self.facts.objectBox(from) != null) return self.fmt("{s}.{s}()", .{ at.text, if (types.get(view) == .write_view) "write" else "read" });
                at = .{ .text = try self.fmt("{s}.value", .{at.text}), .ptr = true };
                from = self.facts.layout(.boxedType, from).?;
            },
            // A handle is a pointer: reached through a pointer to it, it is
            // dereferenced first.
            .handle => {
                // A counted API object gives the view it holds, the same
                // two words, `s.read()`.
                if (self.facts.objectHandle(from) != null) return self.fmt("{s}.read()", .{at.text});
                const handle = if (at.ptr) try self.fmt("({s}).*", .{at.text}) else at.text;
                at = .{ .text = try self.fmt("{s}.value", .{handle}), .ptr = false };
                from = types.get(from).shared;
            },
            // An array's address is a slice; a List's elements are its items.
            .elems => return if (types.get(from) == .array)
                (if (at.ptr) at.text else try self.fmt("&{s}", .{at.text}))
            else
                self.fmt("{s}.items()", .{at.text}),
            .text => return self.fmt("{s}.bytes()", .{at.text}),
            .read_only => return at.text,
            // The view of the value inside, or `none`.
            .optional => {
                const name = try self.hiddenStorage(node, .viewed, .pointer, .next);
                const inner = try self.viewChain(node, .{ .text = name, .ptr = true }, types.get(from).optional, rows[i + 1 ..], types.get(view).optional, false);
                if (self.routesPayload(types.get(from).optional)) {
                    const ptr = if (at.ptr) at.text else try self.fmt("&({s})", .{at.text});
                    const viewed = try self.fmt("(if (" ++ rt(.somePtr) ++ "({s})) |{s}| {s} else null)", .{ ptr, name, inner });
                    // A view that is the value it views (`sema.wordBits`)
                    // has the value's optional, which goes through the
                    // helpers too.
                    if (types.get(view) == .optional and self.routesPayload(types.get(view).optional)) return self.fmt(rt(.pack) ++ "({s}, {s})", .{ try self.typeText(view), viewed });
                    return viewed;
                }
                const value = if (at.ptr) try self.fmt("({s}).*", .{at.text}) else at.text;
                return self.fmt("(if ({s}) |*{s}| {s} else null)", .{ value, name, inner });
            },
            .callable => unreachable,
            .erase => return self.erasedObject(node, at),
            // A code's error value, a constant of the program.
            .code => at = .{ .text = try self.fmt(rt(.codeView) ++ "({s})", .{if (at.ptr) try self.fmt("({s}).*", .{at.text}) else at.text}), .ptr = true },
        };
        const ptr = if (at.ptr) at.text else try self.fmt("&{s}", .{at.text});
        return switch (types.get(view)) {
            .read_view => if (as_ptr) ptr else self.fmt(rt(.readView) ++ "({s})", .{ptr}),
            else => ptr,
        };
    }

    fn emitName(self: *Emitter, sexp: Sexp, tail: bool) Error!void {
        const name = self.srcText(sexp);
        if (self.localOf(sexp)) |local| {
            if (self.rt_names and !self.keep_comptime and self.facts.symbols.items[local.sym].flags.comptime_known) {
                return self.w.print(rt(.rt) ++ "({s})", .{local.zig_name});
            }
            if (tail and self.ptr_tail and local.is_ptr) return self.w.writeAll(local.zig_name);
            if (self.subjectView(sexp, local)) |inner| return self.writeSubjectView(inner, local.zig_name);
            return if (tail and try self.takesTail(sexp, local)) self.writeTake(local) else self.writeLocalPlace(local);
        }
        if (self.facts.node(.isNoneLeaf, sexp)) {
            if (self_check) if (self.typeOf(sexp)) |t| if (self.isEnumTy(t)) return self.unsupported(sexp, "`none` with an enum type");
            return self.w.writeAll("null");
        }
        if (facts.syntax.isBlockText(name)) return self.w.writeAll(try facts.syntax.zigLiteral(self.arena.allocator(), name));
        if (name[0] == '\'') return writeSingleQuoted(self.w, name);
        if (facts.syntax.isFloatLiteralText(name)) {
            // Typed, so arithmetic on literals rounds like run-time Float math.
            return self.writeTypedNumber(self.typeOf(sexp) orelse self.facts.types.float_id, name);
        }
        if (isLiteralText(name)) return self.w.writeAll(name);
        // A built-in type named in an expression: `Endian.big`.
        if (self.facts.node(.symbolOf, sexp)) |id| if (self.facts.isBuiltinEnum(id)) return self.writeNominalName(id);
        if (self.facts.node(.symbolOf, sexp)) |id| if (self.facts.moduleOf(id)) |module| return self.writeModuleZig(module);
        if (self.rt_names and !self.keep_comptime and self.isModuleConst(sexp)) {
            try self.w.writeAll(rt(.rt) ++ "(");
            try self.writeModuleName(name);
            return self.w.writeAll(")");
        }
        try self.writeModuleName(name);
    }

    /// `@as(T, v)` for the number literal `text` given type `ty`, its
    /// value written by `writeFloatValue` for a float literal.
    fn writeTypedNumber(self: *Emitter, ty: TypeId, text: []const u8) Error!void {
        try self.writeAsOpen(ty);
        if (facts.syntax.isFloatLiteralText(text)) try self.writeFloatValue(text, ty) else try self.w.writeAll(text);
        try self.w.writeAll(")");
    }

    /// The float literal `text`, of type `ty`, as Zig reads it to the value
    /// every checker reads (`facts.syntax.floatLiteralValue`): as written,
    /// unless Zig would read it as another value
    /// (`zigMisreadsFloatLiteral`), then that value's exact hexadecimal
    /// form. Of a type parameter, which may be F32 or Float, a literal Zig
    /// misreads as either is chosen by the type: `if (T == f32) A else B`.
    fn writeFloatValue(self: *Emitter, text: []const u8, ty: TypeId) Error!void {
        var inner = ty;
        while (self.facts.types.get(inner) == .optional) inner = self.facts.types.get(inner).optional;
        switch (self.floatBitsOf(inner)) {
            32 => return self.writeFloatAs(f32, text),
            64 => return self.writeFloatAs(f64, text),
            else => {},
        }
        if (!facts.syntax.zigMisreadsFloatLiteral(f32, text) and !facts.syntax.zigMisreadsFloatLiteral(f64, text)) return self.writePlainFloat(text);
        try self.w.writeAll("if (");
        try self.emitTypeTy(inner);
        try self.w.writeAll(" == f32) ");
        try self.writeFloatAs(f32, text);
        try self.w.writeAll(" else ");
        try self.writeFloatAs(f64, text);
    }

    /// The float literal `text` as Zig reads it to its value in `F`.
    fn writeFloatAs(self: *Emitter, comptime F: type, text: []const u8) Error!void {
        if (!facts.syntax.zigMisreadsFloatLiteral(F, text)) return self.writePlainFloat(text);
        // Exact in f128, so Zig reads it as this value.
        try self.w.print("{x}", .{facts.syntax.floatLiteralValue(F, text).?});
    }

    /// A float literal as written, `.5` as `0.5`, which Zig has.
    fn writePlainFloat(self: *Emitter, text: []const u8) Error!void {
        try self.w.print("{s}{s}", .{ if (text[0] == '.') "0" else "", text });
    }

    /// The width of the float type `ty` is, or holds as an optional; 0
    /// for any other type, a type parameter among them.
    fn floatBitsOf(self: *Emitter, ty: TypeId) u16 {
        return switch (self.facts.types.get(ty)) {
            .float_literal => 64,
            .float => |f| if (f.bits == 0) 64 else f.bits,
            .optional => |inner| self.floatBitsOf(inner),
            else => 0,
        };
    }

    /// A module constant, or a generic type's value parameter: a
    /// compile-time name without a local.
    fn isModuleConst(self: *Emitter, sexp: Sexp) bool {
        const id = self.facts.node(.symbolOf, sexp) orelse return false;
        const sym = self.facts.symbols.items[id];
        return (sym.kind == .local or sym.kind == .param) and sym.flags.comptime_known;
    }

    /// A module-level name. Inside a type with a method of the same name,
    /// Zig would find both, so it is qualified with the module itself.
    fn writeModuleName(self: *Emitter, name: []const u8) Error!void {
        if (self.nominal) |n| if (n.rig_methods.contains(name)) {
            self.uses_module = true;
            try self.w.writeAll("__rig_module.");
        };
        try self.w.print("{f}", .{ident(name)});
    }

    /// Whether `sexp`, the value being emitted, is the value whose use is
    /// known or a part of it (`facts.syntax.valueParts`), directly or as the
    /// block whose tail the part is.
    fn partOfUse(self: *Emitter, sexp: Sexp) Error!bool {
        if (self.use_node == .nil) return false;
        if (sameNode(sexp, self.use_node)) return true;
        // A `raw` block gives what its body gives.
        if (self.use_node.isKind(.raw_block)) {
            const body = ir.RawBlock.body(self.use_node);
            return sameNode(sexp, body) or sameNode(sexp, facts.syntax.tailOf(body));
        }
        if (self.use_node.isKind(.match)) {
            const parts = try self.matchParts(self.use_node);
            const tail = facts.syntax.tailOf(sexp);
            return (if (partKey(sexp)) |k| parts.contains(k) else false) or
                (if (partKey(tail)) |k| parts.contains(k) else false);
        }
        var parts = facts.syntax.valueParts(self.use_node);
        while (parts.next()) |p| if (sameNode(p.node, sexp) or sameNode(p.node, facts.syntax.tailOf(sexp))) return true;
        return false;
    }

    /// The value parts of `match` (`facts.syntax.valueParts`), one per
    /// arm, as a set.
    fn matchParts(self: *Emitter, match: Sexp) Error!*const std.AutoHashMapUnmanaged(PartKey, void) {
        const a = self.arena.allocator();
        const entry = try self.match_parts.getOrPut(a, partKey(match).?);
        if (!entry.found_existing) {
            entry.value_ptr.* = .empty;
            var parts = facts.syntax.valueParts(match);
            while (parts.next()) |p| if (partKey(p.node)) |k| try entry.value_ptr.put(a, k, {});
        }
        return entry.value_ptr;
    }

    /// Whether name `sexp`, at a tail of the value being emitted, moves
    /// out of `local`: only where the value's context takes it
    /// (`facts.Use`), never where it is read in place. A binding no drop
    /// flag guards has nothing to disarm. A value whose context recorded
    /// no use is an internal error in every build: neither a move nor a
    /// read is right without one.
    fn takesTail(self: *Emitter, sexp: Sexp, local: *const Local) Error!bool {
        if (consumeFlag(local) == null) return false;
        if (self.facts.node(.readsInPlace, sexp)) return false;
        const use = self.use orelse return self.unsupported(sexp, "a value whose use no context recorded");
        return use == .take;
    }

    /// `local`'s value moving out: `rig.take(&flag, x)`, which yields `x`
    /// and disarms a scope-exit drop (`consumeFlag`), or `x` when no drop
    /// is armed.
    fn writeTake(self: *Emitter, local: *const Local) Error!void {
        const flag = consumeFlag(local) orelse return self.writeLocalPlace(local);
        try self.w.print(rt(.take) ++ "(&{s}, ", .{flag});
        try self.writeLocalPlace(local);
        try self.w.writeAll(")");
    }

    /// A value stored into a field, payload, or element: a write view is
    /// stored as its pointer.
    fn emitStored(self: *Emitter, e: Sexp) Error!void {
        if (self.isPtrViewExpr(e) and !self.facts.node(.readsThrough, e)) return self.emitWriteViewPtr(e);
        try self.emitBare(e);
    }

    /// Whether every name in `e` is a constant binding, so folding it
    /// drops no reference Zig would miss (a branch a constant condition
    /// skips may name other locals).
    fn onlyConstantLeaves(self: *Emitter, e: Sexp) bool {
        switch (e) {
            .src => {
                const sym = self.facts.node(.symbolOf, e) orelse return true;
                return self.facts.isConstInt(sym);
            },
            .list => {
                // A compile-time call's value is a constant.
                if (self.facts.ctValueOf(e) != null) return true;
                for (e.items()) |c| if (!self.onlyConstantLeaves(c)) return false;
                return true;
            },
            else => return true,
        }
    }

    /// Every leaf of `e` is a literal.
    fn literalLeaves(self: *Emitter, e: Sexp) bool {
        switch (e) {
            .src => return self.facts.node(.symbolOf, e) == null,
            .list => {
                for (e.items()) |c| if (!self.literalLeaves(c)) return false;
                return true;
            },
            else => return true,
        }
    }

    fn emitIntConstant(self: *Emitter, sexp: Sexp, v: Wide) Error!void {
        const t = self.typeOf(sexp);
        const concrete = t != null and self.facts.types.get(t.?) == .int;
        if (concrete) {
            try self.writeAsOpen(t.?);
            return self.w.print("{d})", .{v});
        }
        if (v < 0) return self.w.print("({d})", .{v});
        try self.w.print("{d}", .{v});
    }

    /// The number type an expression yields, with literal types at their
    /// defaults; null for anything else.
    fn numericValueTy(self: *Emitter, e: Sexp) ?TypeId {
        const t = self.typeOf(e) orelse return null;
        return switch (self.facts.types.get(t)) {
            .int, .float => t,
            .int_literal => self.facts.types.int_id,
            .float_literal => self.facts.types.float_id,
            else => null,
        };
    }

    /// The type parameter whose value the branch `e` gives, each of its
    /// parts literals; null for any other. (No branch gives a literal
    /// beside a `T`, so its first leaf tells.)
    fn literalBranchTy(self: *Emitter, e: Sexp) ?TypeId {
        const t = self.typeOf(e) orelse return null;
        if (self.facts.types.get(t) != .type_var) return null;
        var leaf = e;
        while (true) leaf = switch (leaf.kind() orelse break) {
            .@"if", .match, .block => blk: {
                var parts = facts.syntax.valueParts(leaf);
                break :blk (parts.next() orelse return null).node;
            },
            .neg => ir.Neg.operand(leaf),
            .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .@"&", .@"|", .@"^", .@"<<", .@"<<%", .@">>" => ir.get(leaf, .left),
            else => return null,
        };
        return if (leaf == .src and isNumberText(self.srcText(leaf))) t else null;
    }

    fn hasPayloadVariants(self: *Emitter, ty: TypeId) bool {
        const decl = self.facts.nominalDecl(ty) orelse return false;
        for (decl.symbol().fields orelse return false) |f| {
            if (f.is_variant and f.payload != null and f.payload.?.len > 0) return true;
        }
        return false;
    }

    fn isEnumTy(self: *Emitter, ty: TypeId) bool {
        const decl = self.facts.nominalDecl(ty) orelse return false;
        for (decl.symbol().fields orelse return false) |f| if (f.is_variant) return true;
        return false;
    }

    /// An expression whose value is a writable slice `![]T`.
    fn isWriteSliceExpr(self: *Emitter, e: Sexp) bool {
        const t = self.typeOf(e) orelse return false;
        return self.facts.layout(.writeSliceElem, t) != null;
    }

    /// An expression whose value is a pointer view (see `isPtrViewTy`).
    fn isPtrViewExpr(self: *Emitter, e: Sexp) bool {
        const t = self.typeOf(e) orelse return false;
        return self.isPtrViewTy(t);
    }

    /// A view held as a pointer: a write view, and a read view of a
    /// value that owns resources or holds a `Cell` (see `readViewIsPtr`).
    /// A `![]T` is a Zig slice, which points at its elements itself.
    fn isPtrViewTy(self: *Emitter, ty: TypeId) bool {
        return self.facts.layout(.viewHeldAsPointer, ty);
    }

    /// A read view of a scalar or a view is a copy
    /// (`sema.viewByValue`); anything else is viewed by address.
    fn readViewIsPtr(self: *Emitter, inner: TypeId) bool {
        return !self.facts.layout(.viewByValue, inner);
    }

    /// The `T` of a read view `?T` whose form depends on a generic
    /// type's arguments: `T` holds a type parameter and neither owns
    /// resources nor holds a Cell on its own. It is emitted as
    /// `rig.ReadView(T)`, which applies `readViewIsPtr`'s rule to each
    /// instance, so an instance agrees with the code that uses it
    /// (`?Wrap[Int]` is a copy). Code that depends on the form goes through
    /// `rig.readView` and `rig.viewed`; the rest treats it as a pointer, since
    /// Zig reaches fields and methods through either.
    fn genericReadView(self: *Emitter, ty: TypeId) ?TypeId {
        return self.facts.layout(.genericReadView, ty);
    }

    fn genericReadViewOf(self: *Emitter, e: Sexp) ?TypeId {
        return self.genericReadView(self.typeOf(e) orelse return null);
    }

    /// `?x` or `!x` held by pointer: the address of `x`, or for a generic
    /// read view, `rig.readView` of it.
    fn emitViewAddress(self: *Emitter, e: Sexp) Error!void {
        if (self.viewAt(e)) |view| if (!view.has(.read_only) and view.callable() == null) return self.emitView(e, view, false, true);
        const operand = ir.get(e, .operand);
        // A read view reaches a List element through a read-only slot, a
        // write view through a writable one.
        const saved_read = self.read_place;
        defer self.read_place = saved_read;
        self.read_place = e.isKind(.read);
        const views_on = if (self.typeOf(operand)) |t| self.facts.types.get(t) == .read_view else false;
        if (views_on or !e.isKind(.read)) return self.emitAddressOf(operand);
        return self.emitReadView(operand, self.genericReadViewOf(e) != null);
    }

    /// A read view of `operand` as a view held by address: its address,
    /// or for a generic read view (`generic`), `rig.readView` of it, which
    /// gives each instance the view its type is viewed as. A view written
    /// `?x` and one made where a view is expected are written alike.
    fn emitReadView(self: *Emitter, operand: Sexp, generic: bool) Error!void {
        const saved_read = self.read_place;
        defer self.read_place = saved_read;
        self.read_place = true;
        if (generic) try self.w.writeAll(rt(.readView) ++ "(");
        try self.emitAddressOf(operand);
        if (generic) try self.w.writeAll(")");
    }

    /// `rig.viewed(T, `: the value a generic read view reaches; the
    /// caller writes the view and the `)`.
    fn writeViewedOpen(self: *Emitter, inner: TypeId) Error!void {
        try self.w.writeAll(rt(.viewed) ++ "(");
        try self.emitTypeTy(inner);
        try self.w.writeAll(", ");
    }

    /// Whether `e`, yielded where a value of `ty` goes, is a view held by
    /// pointer that stays one: `ty` is such a view, or an optional of one.
    fn yieldsPointer(self: *Emitter, e: Sexp, ty: TypeId) bool {
        // An optional that goes through the helpers is packed (`emitLift`):
        // a generic read view in `rig.Opt(rig.ReadView(T))` is one.
        if (self.packsOptional(ty)) return false;
        return self.isPtrViewExpr(e) and self.isPtrViewTy(self.unwrapOptionals(ty));
    }

    /// `e` yielded where a value of `ty` goes: a view yielded where a
    /// view or an optional view goes stays a view.
    fn emitValueAs(self: *Emitter, e: Sexp, ty: ?TypeId) Error!void {
        if (ty) |t| if (self.yieldsPointer(e, t)) return self.emitWriteViewPtr(e);
        // A branch's `none` has the optional type of the value: Zig would
        // otherwise give `null` a type of its own, which a branch beside
        // it, or a reference to the branch's value, does not share. A
        // nested `if` of `none`s alone is that type too.
        if (ty) |t| if (self.facts.types.get(t) == .optional) {
            if (self.facts.node(.isNoneLeaf, e)) {
                if (self.routesPayload(self.facts.types.get(t).optional)) {
                    try self.w.writeAll(rt(.pack) ++ "(");
                    try self.emitTypeTy(t);
                    return self.w.writeAll(", null)");
                }
                try self.writeAsOpen(t);
                return self.w.writeAll("null)");
            }
            if (e.isKind(.@"if") and self.typeOf(e) == self.facts.types.none_id) return self.emitIfYieldAs(e, .value, t);
        };
        // A branch's `?String` is a slice, so a literal in one branch and a
        // slice in another have one Zig type.
        if (ty) |t| if (self.unwrapOptional(t) == self.facts.types.string_view_id or self.unwrapOptional(t) == self.facts.types.static_id) {
            try self.w.writeAll("@as(");
            try self.emitTypeTy(t);
            try self.w.writeAll(", ");
            self.bare = true;
            try self.emitValue(e, true);
            return self.w.writeAll(")");
        };
        try self.emitValue(e, true);
    }

    /// `e` where a value of type `target` goes: a view held by pointer
    /// lifted into an optional of that view is the pointer itself, never
    /// the value it reaches.
    fn emitBareAs(self: *Emitter, e: Sexp, target: ?TypeId) Error!void {
        if (target) |t| if (self.facts.types.get(t) == .optional and self.isPtrViewExpr(e) and self.isPtrViewTy(self.unwrapOptionals(t))) return self.emitWriteViewPtr(e);
        try self.emitBare(e);
    }

    // ---- optionals ------------------------------------------------------------
    //
    // A `T?` whose payload is routed (`Facts.optionalRouted`) is written
    // `rig.Opt(T)`, and each operation on it goes through the runtime's
    // helpers: `rig.some(x)` gives Zig's `?T` for a test, `??`, `?`, or
    // `as`; `rig.somePtr(&x)` the payload's address for a `|*v|` capture;
    // and `rig.pack(O, z)` makes the `O` a Zig `?T` stands for, where a `T`
    // or `none` becomes one (`emitLift`). Every other optional is Zig's
    // `?T`, which each form uses directly.

    /// Whether a `T?` of payload `inner` goes through the helpers.
    fn routesPayload(self: *Emitter, inner: TypeId) bool {
        return self.facts.layout(.optionalRouted, .{ inner, self.strict_optionals });
    }

    /// Whether `ty` itself, not a view of it, is an optional that goes
    /// through the helpers.
    fn packsOptional(self: *Emitter, ty: TypeId) bool {
        return switch (self.facts.types.get(ty)) {
            .optional => |inner| self.routesPayload(inner),
            else => false,
        };
    }

    /// Whether `ty`, through any views, is an optional whose payload goes
    /// through the helpers.
    fn routedOptional(self: *Emitter, ty: ?TypeId) bool {
        const t = ty orelse return false;
        return switch (self.facts.types.get(self.peelViews(t))) {
            .optional => |inner| self.routesPayload(inner),
            else => false,
        };
    }

    /// Where `form`, a `??` or `e?`, unwraps `holder` through a read view
    /// to a view of the value inside held by address (`ExprCheck.unwrapThrough`):
    /// that view as a Zig optional, the address of the value inside,
    /// `rig.somePtr(p)`, or a String's bytes. False, writing nothing, for
    /// any other: a value copied out, or a view of one held by value.
    fn emitViewedPayload(self: *Emitter, form: Sexp, holder: Sexp) Error!bool {
        const held = self.typeOf(holder) orelse return false;
        if (self.facts.types.get(held) != .read_view) return false;
        const value = switch (self.facts.types.get(self.peelViews(held))) {
            .optional => |inner| inner,
            else => return false,
        };
        if (self.facts.layout(.isReadOrWriteView, value)) return false;
        const gives = self.typeOf(form) orelse return false;
        const view = switch (self.facts.types.get(gives)) {
            .optional => |inner| inner,
            else => gives,
        };
        // Through a generic view (`rig.ReadView`), the value inside is
        // viewed as the instance's `T` is.
        if (self.genericReadView(held)) |opt| if (self.facts.types.get(view) == .read_view) {
            try self.w.writeAll(rt(.someView) ++ "(");
            try self.emitTypeTy(opt);
            try self.w.writeAll(", ");
            try self.emitWriteViewPtr(holder);
            try self.w.writeAll(")");
            return true;
        };
        if (view == self.facts.types.string_view_id and value == self.facts.types.string_id) {
            // The capture is in scope only in its own branch, which holds
            // no other: one name serves every such unwrap.
            try self.w.writeAll("(if (" ++ rt(.somePtr) ++ "(");
            try self.emitWriteViewPtr(holder);
            try self.w.writeAll(")) |__rig_text| @as(?[]const u8, __rig_text.bytes()) else null)");
            return true;
        }
        const viewed = switch (self.facts.types.get(view)) {
            .read_view => |inner| inner,
            else => return false,
        };
        if (viewed != value or !self.facts.layout(.viewHeldAsPointer, view)) return false;
        try self.w.writeAll(rt(.somePtr) ++ "(");
        try self.emitWriteViewPtr(holder);
        try self.w.writeAll(")");
        return true;
    }

    /// How `catch` form `form` gives a view of the value its made left
    /// gives (`ExprCheck.madeViewed`): held by address, as a String's
    /// bytes, or not at all.
    fn catchViewsValue(self: *Emitter, form: Sexp) enum { no, address, bytes } {
        const gives = self.typeOf(form) orelse return .no;
        const left = self.typeOf(ir.Catch.value(form)) orelse return .no;
        const value = switch (self.facts.types.get(left)) {
            .fallible => |f| f.ok,
            else => return .no,
        };
        if (gives == self.facts.types.string_view_id) return if (value == self.facts.types.string_id) .bytes else .no;
        const viewed = switch (self.facts.types.get(gives)) {
            .read_view => |inner| inner,
            else => return .no,
        };
        return if (value == viewed and self.facts.layout(.viewHeldAsPointer, gives)) .address else .no;
    }

    /// `rig.some(` when `e`'s optional goes through the helpers; the
    /// caller writes `e` and `closeSome`.
    fn openSome(self: *Emitter, e: Sexp) Error!bool {
        if (!self.routedOptional(self.typeOf(e))) return false;
        try self.w.writeAll(rt(.some) ++ "(");
        return true;
    }

    fn closeSome(self: *Emitter, open: bool) Error!void {
        if (open) try self.w.writeAll(")");
    }

    /// `e`, whose value becomes the optional `lift.into` where it goes,
    /// packed level by level into each optional that goes through the
    /// helpers (`rig.pack(O, e)`, and `rig.pack(O, null)` for `none`);
    /// Zig lifts it into any other.
    fn emitLift(self: *Emitter, e: Sexp, lift: facts.Lift, tail: bool) Error!void {
        const saved = self.making(e, .lift);
        defer self.coercing = saved;
        const opened = try self.openPacks(lift.into, facts.liftLevels(self.facts.types, lift));
        self.bare = true;
        try self.emitValue(e, tail);
        for (0..opened) |_| try self.w.writeAll(")");
    }

    /// `rig.pack(O, ` for each of the outer `levels` levels of the optional
    /// `into` that goes through the helpers; returns how many the caller
    /// closes.
    fn openPacks(self: *Emitter, into: TypeId, levels: u32) Error!u32 {
        var o = into;
        var opened: u32 = 0;
        for (0..levels) |_| {
            const inner = switch (self.facts.types.get(o)) {
                .optional => |inner| inner,
                else => break,
            };
            if (self.routesPayload(inner)) {
                try self.w.writeAll(rt(.pack) ++ "(");
                try self.emitTypeTy(o);
                try self.w.writeAll(", ");
                opened += 1;
            }
            o = inner;
        }
        return opened;
    }

    /// The type `ty` holds under every level of optional; any other type
    /// itself.
    fn unwrapOptionals(self: *Emitter, ty: TypeId) TypeId {
        var inner = ty;
        while (self.facts.types.get(inner) == .optional) inner = self.facts.types.get(inner).optional;
        return inner;
    }

    /// The type a fallible `ty` succeeds with; any other type itself.
    fn unwrapFallible(self: *Emitter, ty: TypeId) TypeId {
        return switch (self.facts.types.get(ty)) {
            .fallible => |inner| inner.ok,
            else => ty,
        };
    }

    /// The type an optional `ty` holds; any other type itself.
    fn unwrapOptional(self: *Emitter, ty: TypeId) TypeId {
        return switch (self.facts.types.get(ty)) {
            .optional => |inner| inner,
            else => ty,
        };
    }

    /// `(e).*`: the value a pointer view reaches.
    fn emitDeref(self: *Emitter, e: Sexp) Error!void {
        if (self.genericReadViewOf(e)) |inner| {
            try self.writeViewedOpen(inner);
            try self.emitWriteViewPtr(e);
            return self.w.writeAll(")");
        }
        try self.w.writeAll("(");
        try self.emitWriteViewPtr(e);
        try self.w.writeAll(").*");
    }

    /// The value a pointer view `e` reaches, switched on where it is. A
    /// generic read view a name holds is reached through the name's
    /// address (`rig.viewedPtr`), so a payload captured by pointer is
    /// the one the view reaches, or the name's own copy, never a copy
    /// in a Zig temporary.
    fn emitSwitchDeref(self: *Emitter, e: Sexp) Error!void {
        if (self.switchesThroughName(e)) {
            const inner = self.genericReadViewOf(e).?;
            try self.w.writeAll(rt(.viewedPtr) ++ "(");
            try self.emitTypeTy(inner);
            try self.w.writeAll(", &");
            try self.emitWriteViewPtr(e);
            return self.w.writeAll(").*");
        }
        try self.emitDeref(e);
    }

    /// Whether `e` is a name holding a generic read view (`?T`, `?Self`).
    fn switchesThroughName(self: *Emitter, e: Sexp) bool {
        return e == .src and self.localOf(e) != null and self.genericReadViewOf(e) != null;
    }

    /// A write view: the pointer a `!T` expression denotes.
    fn emitWriteViewPtr(self: *Emitter, e: Sexp) Error!void {
        const saved = self.ptr_tail;
        defer self.ptr_tail = saved;
        self.ptr_tail = true;
        self.bare = true;
        try self.emitValueWant(e, true, true);
    }

    /// `@as(T, `: the caller writes the value and the `)`.
    fn writeAsOpen(self: *Emitter, ty: TypeId) Error!void {
        try self.w.writeAll("@as(");
        try self.emitTypeTy(ty);
        try self.w.writeAll(", ");
    }

    /// `@intCast(` of `value`, of type `from`, to an unsigned integer
    /// type `to_bits` wide (null when Zig infers it, an enum's backing
    /// type), closed by `closeUnsignedCast` with what it
    /// returns. A signed value narrowed is cast to the unsigned type of
    /// its own width first: Zig lowers a cast from a signed type to a
    /// narrower unsigned one as LLVM `trunc nsw`, a promise that the value
    /// fits the narrower *signed* type, so in a release build any value at
    /// or above the target's sign bit would be poison (`U8(200) >= 128`
    /// false). From the unsigned type the narrowing is `trunc nuw`. When
    /// the target's width is known the first step is `@bitCast`: a
    /// negative value's bits are then above the target's largest value,
    /// so the one unsigned test of the narrowing rejects it too, with the
    /// same panic. An enum's backing type (`to_bits` null) may be as wide
    /// as the value, so there the first step is `@intCast`, which rejects
    /// a negative value itself. A constant is cast when Zig compiles.
    fn openUnsignedCast(self: *Emitter, value: Sexp, from: ?TypeId, to_bits: ?u8) Error!bool {
        try self.w.writeAll("@intCast(");
        const ty = from orelse return false;
        const info = switch (self.facts.types.get(self.peelViews(ty))) {
            .int => |i| i,
            else => return false,
        };
        if (!info.signed or self.literalLeaves(value)) return false;
        if (to_bits) |bits| if (bits >= info.width()) return false;
        try self.w.print("@as(u{d}, @{s}(", .{ info.width(), if (to_bits == null) "intCast" else "bitCast" });
        return true;
    }

    /// The amount of a shift of a `shifted`, checked and in the width Zig
    /// shifts by: `rig.shiftAmount(T, n)`.
    fn emitShiftAmount(self: *Emitter, shifted: ?TypeId, amount: Sexp) Error!void {
        try self.w.writeAll(rt(.shiftAmount) ++ "(");
        try self.emitTypeTy(self.peelViews(shifted orelse self.facts.types.int_id));
        try self.w.writeAll(", ");
        try self.emitBare(amount);
        try self.w.writeAll(")");
    }

    fn closeUnsignedCast(self: *Emitter, through: bool) Error!void {
        try self.w.writeAll(if (through) ")))" else ")");
    }

    /// The pointer a view of `inner` held by address is: a write view's
    /// is mutable, `*T`; a read view's is `*const T`.
    fn emitViewPtrTy(self: *Emitter, inner: TypeId, view: enum { read, write }) Error!void {
        // A write view of a one-word object points at the four-byte
        // alignment containers hold it at, as `emitTypeTy` writes it.
        try self.w.writeAll(if (view == .read) "*const " else if (self.facts.wordAlignedField(inner)) "*align(4) " else "*");
        try self.emitTypeTy(inner);
    }

    /// `*T` / `*const T` for a view type.
    fn emitPointerTy(self: *Emitter, ty: TypeId) Error!void {
        if (self.genericReadView(ty) != null) return self.emitTypeTy(ty);
        switch (self.facts.types.get(ty)) {
            .read_view, .write_view => |inner| try self.emitViewPtrTy(inner, if (self.facts.types.get(ty) == .read_view) .read else .write),
            else => try self.emitTypeTy(ty),
        }
    }

    /// `<x`: the value leaves its binding.
    fn emitMoved(self: *Emitter, inner: Sexp) Error!void {
        if (inner == .src) if (self.localOf(inner)) |local| {
            if (consumeFlag(local) != null) return self.writeTake(local);
        };
        // A field moved out of a local clears the flag its drop waits on.
        if (try self.partsOf(inner)) |at| for (at.local.parts, at.local.part_flags) |p, f| {
            if (!std.mem.eql(u8, p, at.path)) continue;
            try self.w.print(rt(.take) ++ "(&{s}, ", .{f});
            try self.emitBare(inner);
            return self.w.writeAll(")");
        };
        try self.emitBare(inner);
    }

    /// The value of constant arithmetic `e` on integer literals, where a
    /// part of it is not surely a value of every integer type that holds
    /// the whole (`300 - 250`, `3 - 5 + 7`); null for any other.
    fn passesItsType(self: *Emitter, e: Sexp) ?Wide {
        const v = self.facts.constIntOf(e) orelse return null;
        for (rig.children(e)) |c| if (c != .nil) {
            const part = self.facts.constIntOf(c) orelse return null;
            if (part < 0 or part > std.math.maxInt(i8) or self.passesItsType(c) != null) return v;
        };
        return null;
    }

    /// Constant arithmetic `e`, of value `v`, as type parameter `ty`'s: an
    /// integer type is given the value, as a concrete one is, and a float
    /// type computes it, each operation rounded.
    fn emitConstantOf(self: *Emitter, ty: TypeId, e: Sexp, v: Wide) Error!void {
        try self.w.writeAll("(if (@typeInfo(");
        try self.emitTypeTy(ty);
        try self.w.writeAll(") == .float) ");
        try self.emitRounded(ty, e);
        try self.w.writeAll(" else ");
        try self.writeAsOpen(ty);
        try self.w.print("{d}))", .{v});
    }

    /// A constant that wraps, as type parameter `ty`'s: the value its integer
    /// type gives. An instance whose type gives none was refused
    /// (`Requirement.constant`); one that was not stops the build.
    fn emitEach(self: *Emitter, ty: TypeId, each: facts.IntEach) Error!void {
        try self.writeAsOpen(ty);
        try self.w.writeAll("switch (");
        try self.emitTypeTy(ty);
        try self.w.writeAll(") {");
        for (facts.int_each, each) |info, v| if (v) |x| try self.w.print(" {s}{d} => {d},", .{ if (info.signed) "i" else "u", info.width(), x });
        try self.w.writeAll(" else => @compileError(\"internal error: a constant that this type does not hold; please report it\") })");
    }

    /// Constant arithmetic `e` computed in float type `ty`. (One with
    /// another operator is an integer's: `Requirement.whole_division`,
    /// `.integer`.)
    fn emitRounded(self: *Emitter, ty: TypeId, e: Sexp) Error!void {
        if (e == .src) return self.writeTypedNumber(ty, self.srcText(e));
        switch (e.kind().?) {
            .neg => {
                try self.w.writeAll("-");
                try self.emitRounded(ty, ir.Neg.operand(e));
            },
            .@"+", .@"-", .@"*" => {
                try self.w.writeAll("(");
                try self.emitRounded(ty, ir.get(e, .left));
                try self.w.print(" {s} ", .{@tagName(e.kind().?)});
                try self.emitRounded(ty, ir.get(e, .right));
                try self.w.writeAll(")");
            },
            else => {
                try self.writeAsOpen(ty);
                try self.w.print("{d})", .{self.facts.constIntOf(e) orelse return self.unsupported(e, "a constant of a type parameter")});
            },
        }
    }

    fn emitList(self: *Emitter, sexp: Sexp, tail: bool, bare: bool, literal_ty: ?TypeId) Error!void {
        const head = sexp.kind().?;
        const saved_rt = self.rt_names;
        defer self.rt_names = saved_rt;
        if (self.facts.eachConstantOf(sexp)) |each| return self.emitEach(self.typeOf(sexp).?, each.*);
        switch (head) {
            // Literal operands of float or type-parameter arithmetic take
            // its type.
            .@"+", .@"-", .@"*", .@"/", .@"%", .neg => if (literal_ty orelse self.literalTypeOf(sexp)) |f| {
                if (self.facts.types.get(f) == .type_var) if (self.passesItsType(sexp)) |v| return self.emitConstantOf(f, sexp, v);
                self.literal_ty = f;
            },
            else => {},
        }
        if (self.literal_ty == null) switch (head) {
            .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .@"<<", .@"<<%", .@">>", .@"&", .@"|", .@"^", .neg, .@"if" => {
                // Sema computed a constant integer expression (and checked
                // that it fits); its value is written as a literal, so Zig
                // does not evaluate it again with other intermediate types.
                if (self.facts.constIntOf(sexp)) |v| if (self.onlyConstantLeaves(sexp)) return self.emitIntConstant(sexp, v);
            },
            else => {},
        };
        switch (head) {
            .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .@"<<", .@"<<%", .@">>", .neg, .index => self.rt_names = true,
            else => {},
        }
        switch (head) {
            // A destructure's target takes its result out of the
            // statement's results (`emitDestructure`).
            .result_part => try self.w.writeAll(self.part_name),
            // `?a` / `!a` of an array viewed as a slice: the array's address,
            // which Zig takes as a slice.
            .read, .write => if (head == .read) {
                // `?f` of a closure or function views it.
                if (self.typeOf(sexp)) |t| if (self.facts.layout(.callableFn, t) != null) return self.emitFnRef(ir.Read.operand(sexp), self.facts.layout(.callableFnTy, t).?);
                // `?x` of a value held by pointer (a Cell) is its address.
                if (self.isPtrViewExpr(sexp)) return self.emitViewAddress(sexp);
                // A read view held by value of a write view a call gives
                // (`?wr(!x)`) is the value it reaches; a name, field, or
                // element holding one reads through it already.
                const operand = ir.Read.operand(sexp);
                if (operand != .src and !operand.isKind(.member) and !operand.isKind(.index) and self.isPtrViewExpr(operand)) return self.emitDeref(operand);
                // A view of a number literal views a constant of its type,
                // which a branch or a binding takes, never a `comptime_int`;
                // a float literal is written typed already.
                if (operand == .src and self.facts.node(.symbolOf, operand) == null and !facts.syntax.isFloatLiteralText(self.srcText(operand))) if (self.typeOf(sexp)) |t| if (self.facts.layout(.isNumeric, self.peelViews(t))) {
                    try self.writeAsOpen(self.peelViews(t));
                    try self.emitBare(operand);
                    return self.w.writeAll(")");
                };
                // A view never moves its operand, even in tail position.
                self.bare = bare;
                try self.emitValue(operand, false);
            } else if (self.isWriteSliceExpr(sexp))
                // `!x` as a value (an argument, a self) is the place's
                // address; a `![]T` is the slice.
                try self.emitExpr(ir.Write.operand(sexp))
            else
                try self.emitAddressOf(ir.Write.operand(sexp)),
            .move => {
                const operand = ir.Move.operand(sexp);
                // `<p.f` of an optional takes it, leaving `none`; the
                // place's own parts keep their parentheses.
                if (self.facts.node(.takes, sexp)) {
                    try self.w.writeAll(rt(.takeOut) ++ "(");
                    try self.emitAddressOf(operand);
                    return self.w.writeAll(")");
                }
                self.bare = bare;
                if (tail and self.ptr_tail) try self.emitValue(operand, true) else try self.emitMoved(operand);
            },
            .share => try self.emitShare(sexp),
            .box => try self.emitBox(sexp),
            .clone => {
                // `+b` of a viewed handle clones the handle it views. The
                // projection's `?` of a place written bare clones the
                // place, as written, and so does a written `?` of a String
                // place: `+(?r.name)` is `+r.name`.
                const operand = self.clonedPlace(self.seeProjected(ir.Clone.operand(sexp)));
                const ty = self.typeOf(operand).?;
                // `+o` of an optional of a view (`(?R)?`) clones what the
                // view reaches into an owned optional (`R?`).
                if (self.typeOf(sexp)) |out| if (self.clonesThrough(ty, out)) return self.writeCloneThrough(out, operand);
                switch (self.facts.layout(.cloneable, ty)) {
                    .bump => switch (self.facts.types.get(self.peelViews(ty))) {
                        .optional => {
                            try self.w.writeAll(rt(.cloneOptional) ++ "(");
                            try self.emitBare(operand);
                            try self.w.writeAll(")");
                        },
                        .shared => {
                            try self.emitExpr(operand);
                            try self.w.writeAll(".cloneStrong()");
                        },
                        else => {
                            try self.emitExpr(operand);
                            try self.w.writeAll(".cloneWeak()");
                        },
                    },
                    // `+t` of a String copies its bytes, and `+s` of a `?String`
                    // view makes a String of them.
                    .text => if (self.facts.layout(.unwrapViews, ty) == self.facts.types.string_view_id) {
                        try self.w.writeAll(rt(.String) ++ ".of(.{ ");
                        try self.emitBare(operand);
                        try self.w.writeAll(" })");
                    } else {
                        try self.emitExpr(operand);
                        try self.w.writeAll(".clone()");
                    },
                    // Each part cloned as `+` clones it.
                    .deep => {
                        try self.w.writeAll(rt(.cloneValue) ++ "(&(");
                        try self.emitExpr(operand);
                        try self.w.writeAll("))");
                    },
                    // A generic `T` as each instance clones it, which
                    // copies what copies (`rig.cloneAs`).
                    .depends => {
                        try self.w.writeAll(rt(.cloneAs) ++ "(");
                        try self.emitTypeTy(self.typeOf(sexp).?);
                        try self.w.writeAll(", ");
                        try self.emitExpr(operand);
                        try self.w.writeAll(")");
                    },
                    .copy => try self.emitExpr(operand),
                    .no => return self.unsupported(sexp, "a clone of a value that moves"),
                }
            },
            .weak => {
                try self.emitExpr(ir.Weak.operand(sexp));
                try self.w.writeAll(".weakRef()");
            },
            .call => {
                try self.enterLine(sexp);
                try self.emitCall(sexp);
                try self.leaveLine();
            },
            // Compile-time arguments are emitted by the call or type that
            // takes them; sema rejects a bracket list as a value.
            .inst => return self.unsupported(sexp, "a bracket list of compile-time arguments as a value"),
            .ct_call => return self.emitCtCall(self.facts.ctValueOf(sexp) orelse return self.unsupported(sexp, "a compile-time call the checker did not compute")),
            .member, .index => {
                if (self.facts.node(.instanceOf, sexp) != null) return self.unsupported(sexp, "a bracket list of compile-time arguments as a value");
                // A field or element holding a write view denotes the
                // viewed value, unless the pointer itself is wanted.
                const deref = self.isPtrViewExpr(sexp) and !(tail and self.ptr_tail);
                const generic = if (deref) self.genericReadViewOf(sexp) else null;
                // On a `match` subject's path, a generic read view is
                // reached where it is held, never copied.
                const in_place = generic != null and self.onSubjectPath(sexp);
                if (generic) |inner| if (in_place) try self.writeViewedPtrOpen(inner) else try self.writeViewedOpen(inner);
                if (head == .member) try self.emitMember(sexp) else try self.emitIndex(sexp, self.place_chain);
                if (in_place) try self.w.writeAll(").*") else if (generic != null) try self.w.writeAll(")") else if (deref) try self.w.writeAll(".*");
            },
            .builtin => try self.emitBuiltin(sexp),
            .propagate => {
                const operand = ir.Propagate.value(sexp);
                const saved = self.fail_slot;
                defer self.fail_slot = saved;
                // The function's own slot goes on to the call; a function
                // with none, which fails with no fields, gives a slot of
                // its own to a call that takes one.
                const fails_out = self.failsWithFieldsCall(operand);
                if (fails_out and self.fun.has_out) self.fail_slot = .{ .call = operand, .expr = self.fun.out_name };
                try self.markSite(sexp);
                try self.w.writeAll("try ");
                const own = if (fails_out and !self.fun.has_out) try self.openCatchSlot(operand) else null;
                try self.emitExpr(operand);
                try self.closeCatchSlot(own);
            },
            .propagate_none => {
                const operand = ir.PropagateNone.value(sexp);
                try self.w.writeAll("(");
                if (try self.emitViewedPayload(sexp, operand)) {
                    try self.w.writeAll(" orelse ");
                    try self.writeReturnNone();
                    return self.w.writeAll(")");
                }
                const some = try self.openSome(operand);
                try self.emitExpr(operand);
                try self.closeSome(some);
                try self.w.writeAll(" orelse ");
                try self.writeReturnNone();
                try self.w.writeAll(")");
            },
            .neg => {
                const operand = ir.Neg.operand(sexp);
                // Zig rejects the literal `-0` as ambiguous; `0 - 0` is 0.
                if (operand == .src and isIntZeroText(self.srcText(operand))) return self.w.writeAll("0");
                if (laneHelper(.neg, if (self.lowered.?.answersOf(sexp)) |a| a.lane_checked else false)) |helper| {
                    try self.w.print("{s}(", .{helper});
                    try self.emitBare(operand);
                    return self.w.writeAll(")");
                }
                try self.w.writeAll("-");
                try self.emitExpr(operand);
            },
            .not => {
                try self.w.writeAll("!");
                try self.emitExpr(ir.Not.operand(sexp));
            },
            .enum_lit => {
                const name = self.srcText(ir.EnumLit.name(sexp));
                if (self.typeOf(sexp)) |t| if (self.isErrorSetTy(t)) return self.writeErrorMemberValue(self.peelViews(t), name, sexp);
                try self.writeEnumLiteral(sexp, name);
            },
            // `:width`: the tag `__rig_sym.Symbol.@"width"`, never its id.
            .symbol => {
                self.uses_symbols = true;
                try self.w.print("__rig_sym.Symbol.@\"{s}\"", .{self.srcText(ir.Symbol.name(sexp))});
            },
            .@"+", .@"-", .@"*", .@"==", .@"!=", .@"<", .@">", .@"<=", .@">=", .@"&", .@"|", .@"^" => try self.emitInfix(sexp, bare),
            .@"+%", .@"-%", .@"*%", .@"+|", .@"-|" => {
                if ((head == .@"+|" or head == .@"-|") and self.isSimd(self.typeOf(sexp))) {
                    try self.w.writeAll(if (head == .@"+|") rt(.vecAddSat) ++ "(" else rt(.vecSubSat) ++ "(");
                    try self.emitBare(ir.get(sexp, .left));
                    try self.w.writeAll(", ");
                    try self.emitBare(ir.get(sexp, .right));
                    return self.w.writeAll(")");
                }
                // In the expression's type, so that literal operands wrap
                // or saturate as it does rather than as a Zig `comptime_int`.
                if (!bare) try self.w.writeAll("(");
                try self.writeAsOpen(self.typeOf(sexp) orelse self.facts.types.int_id);
                try self.emitBare(ir.get(sexp, .left));
                try self.w.print(") {s} ", .{@tagName(head)});
                try self.emitExpr(ir.get(sexp, .right));
                if (!bare) try self.w.writeAll(")");
            },
            .@"and", .@"or" => {
                if (!bare) try self.w.writeAll("(");
                try self.emitExpr(ir.get(sexp, .left));
                try self.w.writeAll(if (head == .@"and") " and " else " or ");
                try self.emitExpr(ir.get(sexp, .right));
                if (!bare) try self.w.writeAll(")");
            },
            .@"<<", .@"<<%", .@">>" => {
                // Like `+`, a left shift that loses bits (or the sign)
                // overflows (`@shlExact`); `<<%` drops them, as Zig's `<<`
                // does. The amount is checked and cast to the width Zig
                // shifts by (`emitShiftAmount`); the shifted value has the
                // expression's type.
                if (self.isSimd(self.typeOf(sexp))) {
                    try self.w.print("{s}(", .{vecShift(head)});
                    try self.emitBare(ir.get(sexp, .left));
                    try self.w.writeAll(", ");
                    try self.emitBare(ir.get(sexp, .right));
                    return self.w.writeAll(")");
                }
                const shl = head == .@"<<";
                const wrap = head == .@"<<%";
                const parens = !shl and !bare;
                if (parens) try self.w.writeAll("(");
                if (shl) try self.w.writeAll("@shlExact(");
                const shifted = self.typeOf(sexp) orelse self.facts.types.int_id;
                try self.writeAsOpen(shifted);
                try self.emitBare(ir.get(sexp, .left));
                try self.w.writeAll(if (shl) "), " else if (wrap) ") << " else ") >> ");
                try self.emitShiftAmount(shifted, ir.get(sexp, .right));
                if (shl) try self.w.writeAll(")");
                if (parens) try self.w.writeAll(")");
            },
            .@"/", .@"%" => try self.emitDivision(sexp),
            .@"??" => {
                const left = ir.@"??".left(sexp);
                const right = ir.@"??".right(sexp);
                // Where the fallback is itself a `T?`, so is the value:
                // both sides are tested, and the result packed.
                const packed_into = self.optionalFallback(sexp);
                if (packed_into) |o| {
                    try self.w.writeAll(rt(.pack) ++ "(");
                    try self.emitTypeTy(o);
                    try self.w.writeAll(", ");
                }
                try self.w.writeAll("(");
                // A payload copied out is copied from the Zig `?T` the
                // helpers give (`emitFallbackHolder`).
                if (!try self.emitViewedPayload(sexp, left)) {
                    const some = !self.facts.node(.copiesPayload, sexp) and try self.openSome(left);
                    try self.emitFallbackHolder(sexp, left);
                    try self.closeSome(some);
                }
                try self.w.writeAll(" orelse ");
                const some_right = packed_into != null and self.typeOf(right) != self.facts.types.noreturn_id;
                if (some_right) try self.w.writeAll(rt(.some) ++ "(");
                try self.emitFallback(right, sexp);
                if (some_right) try self.w.writeAll(")");
                try self.w.writeAll(")");
                if (packed_into != null) try self.w.writeAll(")");
            },
            .@"catch" => {
                // `(catch expr name? handler)`: the handler replaces the
                // value. A named error is held as the callee's set:
                // `anyerror` for a `T!`.
                const handler = ir.Catch.handler(sexp);
                if (self.catchGivesNothing(sexp)) return self.emitCatchStatement(sexp);
                // Where the handler is a `T?` and the value a `T!`, the
                // value is one too: the handler is tested, and the result
                // packed.
                const packed_into = self.optionalHandler(sexp);
                const some_handler = packed_into != null and self.typeOf(handler) != self.facts.types.noreturn_id;
                // A call that may fail with fields is given a slot of the
                // catch's own.
                const slot = try self.openCatchSlot(ir.Catch.value(sexp));
                if (packed_into) |o| {
                    try self.w.writeAll(rt(.pack) ++ "(");
                    try self.emitTypeTy(o);
                    try self.w.writeAll(", ");
                }
                try self.w.writeAll("(");
                // A view of the value a made left gives, held where the
                // statement holds it (`ExprCheck.madeViewed`), is its
                // address there.
                const viewed = self.catchViewsValue(sexp);
                if (viewed != .no) try self.w.writeAll("if (");
                try self.emitFallbackHolder(sexp, ir.Catch.value(sexp));
                try self.w.writeAll(switch (viewed) {
                    .no => " catch ",
                    .address => ") |*__rig_ok| __rig_ok else ",
                    .bytes => ") |*__rig_ok| __rig_ok.bytes() else ",
                });
                const name = ir.Catch.name(sexp);
                const sym: ?SymbolId = if (name != .nil) self.facts.node(.symbolOf, name) else null;
                if (sym != null and self.facts.layout(.isUsed, sym.?)) {
                    const tmp = try self.hiddenStorage(sexp, .error_value, .owned, .next);
                    try self.w.print("|{s}| ", .{tmp});
                    try self.pushScope();
                    const binding = try self.catchBinding(sym.?, name, tmp, if (slot) |s| s.name else null);
                    if (some_handler) try self.w.writeAll(rt(.some) ++ "(");
                    try self.emitValueBlock(handler, binding, self.typeOf(sexp));
                    if (some_handler) try self.w.writeAll(")");
                    try self.popScope();
                } else {
                    // A catch that binds no error drops its fields first.
                    if (slot) |s| try self.w.print("|{s}_c| if (" ++ rt(.dropFailure) ++ "({s}_c, &{s})) ", .{ s.name, s.name, s.name });
                    if (some_handler) try self.w.writeAll(rt(.some) ++ "(");
                    try self.emitFallback(handler, sexp);
                    if (some_handler) try self.w.writeAll(")");
                    if (slot != null) try self.w.writeAll(" else unreachable");
                }
                try self.w.writeAll(")");
                if (packed_into != null) try self.w.writeAll(")");
                try self.closeCatchSlot(slot);
            },
            .@"if", .match => {
                // Literal branches under a run-time condition need the
                // result's type spelled out.
                const num = self.numericValueTy(sexp) orelse self.literalBranchTy(sexp);
                if (num) |t| {
                    try self.writeAsOpen(t);
                } else if (!bare and head == .@"if") try self.w.writeAll("(");
                if (head == .@"if") try self.emitIfExpr(sexp) else try self.emitMatch(sexp, true, null);
                if (num != null) try self.w.writeAll(")") else if (!bare and head == .@"if") try self.w.writeAll(")");
            },
            .block => try self.emitValueBlock(sexp, .{}, self.typeOf(sexp)),
            // A `raw` block's value is checked when it is text, and the
            // text it wrote as it ends (`openRaw`).
            .raw_block => {
                const saved = self.raw_frame;
                defer self.raw_frame = saved;
                const body = ir.RawBlock.body(sexp);
                const stmts = try self.stmtsOf(body);
                const last = if (stmts.len > 0) stmts[stmts.len - 1] else Sexp.nil;
                const terminates = isTerminatingStmt(last);
                const ty = self.typeOf(sexp);
                const outermost = self.raw_depth == 0;
                const label = if (terminates) "" else try self.fmt("__rig_raw_{d}", .{self.nextId()});
                const open = try self.openRaw(sexp, body, label);
                self.raw_depth += 1;
                defer self.raw_depth -= 1;
                if (open and !terminates) {
                    try self.w.print("break :{s} ", .{label});
                    if (!self.rawFails(last)) self.raw_yield = self.raw_frame.?.state;
                }
                const text = !terminates and outermost and try self.openRawText(self.raw_frame, sexp, ty);
                const frame = self.raw_frame;
                try self.emitValueBlock(body, .{}, ty);
                try self.closeRawText(frame, last, text);
                if (open) try self.w.writeAll(if (terminates) " }" else "; }");
            },
            .@"while", .@"for", .labeled => if (facts.syntax.hasValueBreaks(self.source, sexp)) try self.emitLoopValue(sexp) else return self.unsupported(sexp, "a loop without a value in value position"),
            .array => if (self.lowered.?.holdsParts(sexp)) try self.emitHoistedArray(sexp) else try self.emitArray(sexp),
            .array_fill => try self.emitArrayFill(sexp),
            // A jump as a fallback (`?? return`, `catch break`): a block
            // that leaves, which Zig types as `noreturn`.
            .@"return", .@"break", .@"continue" => {
                try self.w.writeAll("{ ");
                try self.emitStmt(sexp);
                try self.w.writeAll(" }");
            },
            // A call Zig types as `noreturn`, which stands for any value.
            .panic => try self.emitPanic(sexp),
            // A template whose value is used: a String of its pieces, as
            // `String(...)` makes one. Where a `?String` reads it, its
            // buffer holds it (`emitTemplateTemp`).
            .template => {
                // Fixed text (`Checker.templateFolds`): joined when Zig
                // compiles it.
                if (self.typeOf(sexp) == self.facts.types.static_id) {
                    const saved = self.keep_comptime;
                    defer self.keep_comptime = saved;
                    self.keep_comptime = true;
                    try self.w.writeAll(rt(.fixedText) ++ "(");
                    try self.emitPrintArgs(&.{sexp}, .{});
                    return self.w.writeAll(")");
                }
                try self.w.writeAll(rt(.String) ++ ".of(");
                try self.emitPrintArgs(&.{sexp}, .{});
                try self.w.writeAll(")");
            },
            else => return self.unsupported(sexp, "this expression"),
        }
    }

    /// A `catch` whose value goes nowhere, with a handler that gives
    /// nothing, though its value gives something (`Checker.synthCatch`).
    fn catchGivesNothing(self: *Emitter, sexp: Sexp) bool {
        if (self.typeOf(sexp) != self.facts.types.void_id) return false;
        const value_ty = self.typeOf(ir.Catch.value(sexp)) orelse return false;
        return switch (self.facts.types.get(value_ty)) {
            .fallible => |inner| inner.ok != self.facts.types.void_id,
            else => false,
        };
    }

    /// `run() catch |e| print(e)` whose value goes nowhere: Zig's `if` on
    /// the error union, which drops a value and runs the handler on an
    /// error, both branches giving nothing.
    fn emitCatchStatement(self: *Emitter, sexp: Sexp) Error!void {
        const handler = ir.Catch.handler(sexp);
        const ok = try self.fresh("__rig_ok");
        const kept = try self.fresh("__rig_kept");
        const slot = try self.openCatchSlot(ir.Catch.value(sexp));
        try self.w.writeAll("(if (");
        try self.emitFallbackHolder(sexp, ir.Catch.value(sexp));
        try self.w.print(") |{s}| {{ var {s} = {s}; " ++ rt(.drop) ++ "(&{s}); }} else ", .{ ok, kept, ok, kept });
        const name = ir.Catch.name(sexp);
        const sym: ?SymbolId = if (name != .nil) self.facts.node(.symbolOf, name) else null;
        if (sym != null and self.facts.layout(.isUsed, sym.?)) {
            const tmp = try self.hiddenStorage(sexp, .error_value, .owned, .next);
            try self.w.print("|{s}| ", .{tmp});
            try self.pushScope();
            const binding = try self.catchBinding(sym.?, name, tmp, if (slot) |s| s.name else null);
            try self.emitValueBlock(handler, binding, self.facts.types.void_id);
            try self.popScope();
        } else if (slot) |s| {
            // A catch that binds no error drops its fields first.
            try self.w.print("|{s}_c| if (" ++ rt(.dropFailure) ++ "({s}_c, &{s})) ", .{ s.name, s.name, s.name });
            try self.emitValueBlock(handler, .{}, self.facts.types.void_id);
            try self.w.writeAll(" else unreachable");
        } else {
            try self.w.writeAll("|_| ");
            try self.emitValueBlock(handler, .{}, self.facts.types.void_id);
        }
        try self.w.writeAll(")");
        try self.closeCatchSlot(slot);
    }

    /// A statement that gives a value (`facts.syntax.yieldsValue`).
    fn yieldsValue(self: *Emitter, s: Sexp) bool {
        return facts.syntax.yieldsValue(self.source, s);
    }

    /// `&place`, or the pointer itself when the place is already one. A
    /// value that branches, read where its leaves are, is addressed at
    /// the leaf it takes (`emitLeafPtr`), never through Zig's address of
    /// the branching expression, which may be a constant.
    fn emitAddressOf(self: *Emitter, place: Sexp) Error!void {
        if (self.hoistedOf(place)) |h| return self.w.print("{s}{s}", .{ if (h.ptr) "" else "&", h.name });
        if (try self.reachesLeaf(place)) return self.emitLeafPtr(place, self.typeOf(place).?);
        if (place == .src) if (self.localOf(place)) |local| {
            if (local.is_ptr) return self.w.writeAll(local.zig_name);
        };
        if (self.isPtrViewExpr(place)) return self.emitWriteViewPtr(place);
        try self.w.writeAll("&");
        // A bare variant has no Zig type of its own: `&@as(S, .dot)`, the
        // address of a constant (`?.dot`).
        if (place.isKind(.enum_lit)) if (self.typeOf(place)) |t| {
            try self.writeAsOpen(t);
            try self.emitPlace(place);
            return self.w.writeAll(")");
        };
        try self.emitPlace(place);
    }

    /// The runtime helper that checks arithmetic `op` on the integer lanes
    /// of a vector, or null when it is not `checked` so
    /// (`lower.laneChecked`, a recorded fact). Zig's own vector `+`, `-`, `*`, and `-` test LLVM's
    /// overflow bits, which aarch64 gets wrong for wide byte vectors (see
    /// `rig.vecAdd`).
    fn laneHelper(op: Tag, checked: bool) ?[]const u8 {
        if (!checked) return null;
        return switch (op) {
            .@"+" => rt(.vecAdd),
            .@"-" => rt(.vecSub),
            .@"*" => rt(.vecMul),
            .neg => rt(.vecNeg),
            else => unreachable,
        };
    }

    /// A binary operator node: `(op left right)`.
    fn emitInfix(self: *Emitter, sexp: Sexp, bare: bool) Error!void {
        const kind = sexp.kind().?;
        const op = @tagName(kind);
        const is_eq = kind == .@"==" or kind == .@"!=";
        // A comparison reads its operands in place: the projection's `?`
        // of a place written bare compares the place, as written, where
        // the place makes the same comparison (not an ordering by bytes:
        // `order.bytes` below).
        const compares = is_eq or kind == .@"<" or kind == .@"<=" or kind == .@">" or kind == .@">=";
        const written = [2]Sexp{ ir.get(sexp, .left), ir.get(sexp, .right) };
        const operands: [2]Sexp = if (compares)
            .{ self.seeProjected(ir.get(sexp, .left)), self.seeProjected(ir.get(sexp, .right)) }
        else
            .{ ir.get(sexp, .left), ir.get(sexp, .right) };
        // An optional resource made here and compared with `none` is
        // dropped by the test.
        if (is_eq) for ([2]usize{ 0, 1 }) |i| {
            const other = operands[1 - i];
            if (!self.facts.node(.isNoneLeaf, other) or !try self.dropsWhenTested(operands[i])) continue;
            if (kind == .@"!=") try self.w.writeAll("!");
            try self.w.writeAll(rt(.isNone) ++ "(");
            try self.emitBare(operands[i]);
            return self.w.writeAll(")");
        };
        // `none` beside an optional that goes through the helpers tests
        // what `rig.some` gives.
        if (is_eq) for ([2]usize{ 0, 1 }) |i| {
            if (!self.facts.node(.isNoneLeaf, operands[1 - i]) or !self.routedOptional(self.typeOf(operands[i]))) continue;
            if (!bare) try self.w.writeAll("(");
            try self.w.writeAll(rt(.some) ++ "(");
            try self.emitBare(operands[i]);
            try self.w.print(") {s} null", .{op});
            if (!bare) try self.w.writeAll(")");
            return;
        };
        // `e == E.name` on an error that may carry fields tests its code
        // and never its fields.
        if (is_eq) for ([2]usize{ 0, 1 }) |i| {
            const value = operands[1 - i];
            const member = operands[i];
            const vt = self.typeOf(value) orelse continue;
            if (!self.isErrorValueTy(self.peelViews(vt)) or !self.facts.node(.namesErrorMember, member) or member.isKind(.call)) continue;
            const temp = try self.dropsWhenTested(value);
            if (kind == .@"!=") try self.w.writeAll("!");
            try self.w.writeAll(if (temp) rt(.isErrorDiscard) ++ "(" else rt(.isError) ++ "(");
            try self.emitExpr(value);
            try self.w.writeAll(", ");
            const set = self.peelViews(self.typeOf(member) orelse return self.unsupported(member, "an untyped error"));
            const name = if (member.isKind(.enum_lit)) ir.EnumLit.name(member) else ir.Member.name(member);
            try self.writeError(set, self.srcText(name), member);
            return self.w.writeAll(")");
        };
        // A bare `.variant` beside a payload enum tests the variant only.
        if (is_eq) for ([2]usize{ 0, 1 }) |i| {
            const value = operands[1 - i];
            if (!operands[i].isKind(.enum_lit) or !self.isPayloadEnumOperand(value)) continue;
            // A value made here that owns a resource is dropped once
            // tested.
            const temp = try self.dropsWhenTested(value);
            if (kind == .@"!=") try self.w.writeAll("!");
            try self.w.writeAll(if (temp) rt(.isVariantDiscard) ++ "(" else rt(.isVariant) ++ "(");
            try self.emitExpr(value);
            try self.w.writeAll(", ");
            try self.emitExpr(operands[i]);
            return self.w.writeAll(")");
        };
        // `x == K.name`, a member test: which variant `x` holds.
        // The variant is the side that names one: `K.name` or `m.K.name`, its object a
        // type, not a value (`r.name`).
        if (is_eq and self.facts.node(.isMemberTest, sexp)) {
            const i: usize = if (self.namesVariant(operands[1])) 1 else if (self.namesVariant(operands[0])) 0 else if (operands[1].isKind(.member)) 1 else 0;
            const temp = try self.dropsWhenTested(operands[1 - i]);
            if (kind == .@"!=") try self.w.writeAll("!");
            try self.w.writeAll(if (temp) rt(.isVariantDiscard) ++ "(" else rt(.isVariant) ++ "(");
            try self.emitExpr(operands[1 - i]);
            return self.w.print(", .{f})", .{ident(self.srcText(ir.Member.name(operands[i])))});
        }
        // Two errors that may carry fields compare member and fields
        // through the glue (`ErrorValue.__rig_own_eq`); an optional of
        // one holds one too, which `rig.eql` unwraps.
        if (is_eq and (self.holdsErrorValueOpt(operands[0]) or self.holdsErrorValueOpt(operands[1]))) {
            if (kind == .@"!=") try self.w.writeAll("!");
            // Beside a code-only error, an error that carries fields
            // compares its code, as its member's fields are none.
            for ([2]usize{ 0, 1 }) |i| if (!self.holdsErrorValueOpt(operands[i])) {
                try self.w.writeAll(rt(.isError) ++ "(");
                try self.emitExpr(operands[1 - i]);
                try self.w.writeAll(", ");
                try self.emitExpr(operands[i]);
                return self.w.writeAll(")");
            };
            return self.emitCall2(rt(.eql) ++ "(", operands, ")");
        }
        if (is_eq and self.comparesStructurally(operands)) {
            if (kind == .@"!=") try self.w.writeAll("!");
            return self.emitCall2(rt(.eql) ++ "(", .{ comparedPlace(operands[0]), comparedPlace(operands[1]) }, ")");
        }
        if (!is_eq) if (self.orderOperator(kind, operands)) |order| {
            // Strings and byte slices order by their bytes: `?s` of a
            // String is them, as its place is not, so the operands are
            // as written.
            if (order.bytes) {
                if (!bare) try self.w.writeAll("(");
                try self.emitCall2(order.test_, written, ")");
                if (!bare) try self.w.writeAll(")");
                return;
            }
            // A generic `T` orders as its instance does, and a plain
            // enum by its variants' values.
            try self.w.writeAll(rt(.compare) ++ "(");
            try self.emitExpr(operands[0]);
            try self.w.print(", .{s}, ", .{order.op});
            try self.emitExpr(operands[1]);
            return self.w.writeAll(")");
        };
        // An add known not to overflow (`provenOf`).
        if (kind == .@"+" and self.provenOf(sexp).no_overflow) return self.emitCall2(rt(.addProven) ++ "(", operands, ")");
        // An add known not to overflow while a flag holds (`provenIf`).
        if (kind == .@"+") if (self.provenIf(sexp)) |c| if (c.tests.no_overflow) return self.emitCall2(rt(.addIf) ++ "(", operands, try self.fmt(", {s})", .{c.flag}));
        if (laneHelper(kind, if (self.lowered.?.answersOf(sexp)) |a| a.lane_checked else false)) |helper| {
            try self.w.print("{s}(", .{helper});
            try self.emitBare(operands[0]);
            try self.w.writeAll(", ");
            try self.emitBare(operands[1]);
            return self.w.writeAll(")");
        }
        // Masks combine and compare through the runtime (`rig.Mask`), and
        // a comparison of other vectors gives its lanes as a mask.
        if (self.isMask(self.typeOf(sexp))) {
            if (self.isMask(self.typeOf(operands[0])) or self.isMask(self.typeOf(operands[1]))) {
                const f = maskOperator(kind) orelse return self.unsupported(sexp, "this operator on masks");
                return self.emitCall2(f, operands, ")");
            }
            try self.w.writeAll(rt(.mask) ++ "(");
            try self.emitExpr(operands[0]);
            try self.w.print(" {s} ", .{op});
            try self.emitExpr(operands[1]);
            return self.w.writeAll(")");
        }
        if (!bare) try self.w.writeAll("(");
        try self.emitExpr(operands[0]);
        try self.w.print(" {s} ", .{op});
        try self.emitExpr(operands[1]);
        if (!bare) try self.w.writeAll(")");
    }

    /// Operand `o` of an `==` or `!=`, read where it is: `s == ?t` compares
    /// the place `t`, as `s == t` does. An ordering of text takes the
    /// bytes `?t` gives instead.
    fn comparedPlace(o: Sexp) Sexp {
        if (!o.isKind(.read)) return o;
        const p = ir.Read.operand(o);
        return if (p == .src or p.isKind(.member)) p else o;
    }

    /// `a / b` and `a % b` (see `divBuiltin`).
    fn emitDivision(self: *Emitter, sexp: Sexp) Error!void {
        const left = ir.get(sexp, .left);
        const right = ir.get(sexp, .right);
        const builtin = self.divBuiltin(sexp.kind().?, left, right) orelse return self.emitInfix(sexp, false);
        try self.w.print("{s}(", .{builtin});
        try self.emitBare(left);
        try self.w.writeAll(", ");
        try self.emitBare(right);
        try self.w.writeAll(")");
    }

    /// `[a, b, c]` → `[_]T{ a, b, c }`.
    fn emitArray(self: *Emitter, sexp: Sexp) Error!void {
        const elems = ir.Array.elems(sexp);
        const ty = self.typeOf(sexp) orelse return self.unsupported(sexp, "an untyped array literal");
        const arr = self.facts.types.get(self.peelViews(ty));
        if (arr != .array) return self.unsupported(sexp, "this array literal");
        try self.w.writeAll("[_]");
        try self.emitTypeTy(arr.array.elem);
        try self.w.writeAll("{");
        for (elems, 0..) |e, i| {
            try self.w.writeAll(if (i == 0) " " else ", ");
            try self.emitStored(e);
        }
        try self.w.writeAll(if (elems.len > 0) " }" else "}");
    }

    /// An array literal whose elements are evaluated first (`hoistsArgs`):
    /// each that is not pure into a temporary in its turn, as a call's
    /// arguments are (`hoist`), and the array built of them last, so an
    /// element that leaves drops the owned ones made before it.
    /// `[String("a"), mk()!]`:
    ///
    ///     __rig_array_N: {
    ///         var __rig_arg_N_0: rig.String = rig.String.of(.{ "a" });
    ///         var __rig_live_N_0 = true;
    ///         defer if (__rig_live_N_0) rig.drop(&__rig_arg_N_0);
    ///         var __rig_arg_N_1: rig.String = try mk();
    ///         ...
    ///         break :__rig_array_N [_]rig.String{ rig.take(&__rig_live_N_0, __rig_arg_N_0), ... };
    ///     }
    fn emitHoistedArray(self: *Emitter, sexp: Sexp) Error!void {
        const id = self.nextId();
        try self.w.print("__rig_array_{d}: ", .{id});
        try self.openBrace();
        const first = self.hoisted.items.len;
        for (ir.Array.elems(sexp), 0..) |e, i| {
            if (self.varOf(e, .argument) == null) continue;
            try self.hoist(.{ .node = e, .name = "", .flag = try self.fmt("__rig_live_{d}_{d}", .{ id, i }) }, .{ .pair = .{ id, @intCast(i) } }, null, true);
        }
        try self.writeIndent(self.indent);
        try self.w.print("break :__rig_array_{d} ", .{id});
        try self.emitArray(sexp);
        self.hoisted.shrinkRetainingCapacity(first);
        try self.w.writeAll(";\n");
        try self.closeBrace();
    }

    /// `[n of x]` → `@as([n]T, @splat(x))`.
    fn emitArrayFill(self: *Emitter, sexp: Sexp) Error!void {
        const ty = self.typeOf(sexp) orelse return self.unsupported(sexp, "an untyped array literal");
        try self.w.writeAll("@as(");
        try self.emitTypeTy(self.peelViews(ty));
        try self.w.writeAll(", @splat(");
        try self.emitBare(ir.ArrayFill.value(sexp));
        try self.w.writeAll("))");
    }

    /// `x[i]`: bounds-checked element of an array, slice, string, or
    /// `List` of plain data. As a place, a `List` element is `x.slot(i).*`,
    /// and the base of any element is a place too.
    fn emitIndex(self: *Emitter, sexp: Sexp, as_place: bool) Error!void {
        const base = ir.Index.object(sexp);
        const index = ir.Index.index(sexp);
        const base_ty = self.typeOf(base);
        const saved_chain = self.place_chain;
        defer self.place_chain = saved_chain;
        self.place_chain = as_place;

        if (index.isKind(.@"..")) return self.emitSlice(sexp, base, base_ty, index);
        // A lane of a vector is a value, read with its index checked
        // (Zig indexes a vector only at a constant).
        if (base_ty != null and self.facts.types.get(self.peelViews(base_ty.?)) == .simd) {
            self.place_chain = false;
            try self.w.writeAll(rt(.lane) ++ "(");
            try self.emitBare(base);
            try self.w.writeAll(", ");
            try self.emitBare(index);
            return self.w.writeAll(")");
        }
        // An element of a Cell's List is a copy; `c[i] = x` is `emitPlaceAssign`'s.
        if (base_ty != null and self.isCellListTy(base_ty.?)) {
            try self.emitCellPtr(base);
            try self.w.writeAll(".listAt(");
            self.place_chain = false;
            try self.emitBare(index);
            return self.w.writeAll(")");
        }
        // A shared handle's element is its value's.
        const held_ty: ?TypeId = if (base_ty) |t| self.facts.layout(.unwrapReadAccess, t) else null;
        // An element that is not copied (`readsInPlace`) is reached
        // where it is, as a field is: never a copy of its bits.
        const in_place = as_place or self.elemInPlace(sexp);
        // A table's slot: by a `Slot[n]`, with no test, unless every test
        // is made (`no_proofs`); by an integer, tested against `n`.
        if (held_ty != null and self.facts.layout(.tableElem, self.peelViews(held_ty.?)) != null) {
            try self.emitIndexBase(base, base_ty, .expr);
            // A slot a write reaches is reached to write; every other is
            // read-only, so a table held as written never grows for a read.
            const method = if (!in_place) "at" else if (self.facts.node(.isTableWrite, sexp)) "slot" else "constSlot";
            const by_slot = if (self.typeOf(index)) |t| self.facts.types.get(t) == .slot else false;
            try self.w.print(".{s}{s}(", .{ method, if (by_slot and !self.no_proofs) "" else "Int" });
            self.place_chain = false;
            try self.emitBare(index);
            try self.w.writeAll(if (in_place) ").*" else ")");
            return;
        }
        if (held_ty != null and self.isListTy(held_ty.?)) {
            try self.emitIndexBase(base, base_ty, .expr);
            const method = if (!in_place) "at" else if (self.read_place or !as_place or self.throughReadView(base)) "constSlot" else "slot";
            // The tests known to pass are omitted (`provenOf`), and those
            // known while a flag holds, while it does (`provenIf`).
            const proven = provenTests(self.provenOf(sexp));
            const cond = self.provenIf(sexp);
            try self.w.print(".{s}{s}(", .{ method, if (cond != null or proven != null) "Proven" else "" });
            // The index itself is a value, even inside an assignment target.
            self.place_chain = false;
            try self.emitBare(index);
            try self.writeChecks(proven, cond);
            try self.w.writeAll(if (in_place) ").*" else ")");
            return;
        }
        const array_len: ?TypeId = if (held_ty) |t| switch (self.facts.types.get(t)) {
            .array => |a| a.len,
            else => null,
        } else null;
        // A value read from a constant is a run-time value (`readsFixed`).
        const fixed = !in_place and self.readsFixed(sexp, base, index);
        if (fixed) try self.w.writeAll(rt(.rt) ++ "(");
        const n = array_len orelse {
            // A string or slice: its length is only known when it runs,
            // and `rig.at` and `rig.elemPtr` evaluate it once. Only a `![]T`
            // is assigned through.
            // A test known to pass is omitted (`provenOf`), and one known
            // while a flag holds, while it does (`provenIf`).
            const proven = provenTests(self.provenOf(sexp));
            const cond = self.provenIf(sexp);
            const checked = cond != null or proven != null;
            try self.w.print("{s}(", .{if (in_place) (if (checked) rt(.elemPtrProven) else rt(.elemPtr)) else if (checked) rt(.atProven) else rt(.at)});
            // A String's byte is read from its bytes where they are.
            if (if (base_ty) |t| self.stringReach(t) else null) |reach| {
                self.place_chain = false;
                try self.emitBaseExpr(base);
                try self.w.print("{s}.bytes()", .{reach});
            } else try self.emitIndexBase(base, base_ty, .bare);
            try self.w.writeAll(", ");
            self.place_chain = false;
            try self.emitBare(index);
            try self.writeChecks(proven, cond);
            try self.w.writeAll(if (in_place) ").*" else ")");
            if (fixed) try self.w.writeAll(")");
            return;
        };
        const may_be_empty = switch (self.facts.types.get(n)) {
            .ct_value => |v| v.int == 0,
            else => true,
        };
        if (may_be_empty) {
            // Zig rejects indexing an empty array, and a length that is a
            // compile-time parameter may be 0: the element is reached
            // through a slice of the array.
            try self.w.writeAll(rt(.elems) ++ "(");
            const saved_read = self.read_place;
            if (!as_place) self.read_place = true;
            try self.emitIndexBase(base, base_ty, .address);
            self.read_place = saved_read;
            try self.w.writeAll(")[" ++ rt(.indexBelow) ++ "(");
            self.place_chain = false;
            try self.emitBare(index);
            try self.w.writeAll(", ");
            try self.emitTypeTy(n);
            try self.w.writeAll(")]");
            if (fixed) try self.w.writeAll(")");
            return;
        }
        // An array literal is indexed through parentheses: `([_]T{ ... })[i]`.
        const literal = base.isKind(.array);
        if (literal) try self.w.writeAll("(");
        try self.emitIndexBase(base, base_ty, .expr);
        if (literal) try self.w.writeAll(")");
        try self.w.writeAll("[");
        self.place_chain = false;
        // Sema checked a constant index against a known length.
        if (isNonNegativeIntLiteral(self.source, index)) {
            try self.emitExpr(index);
        } else {
            try self.w.writeAll(rt(.indexBelow) ++ "(");
            try self.emitBare(index);
            try self.w.writeAll(", ");
            try self.emitTypeTy(n);
            try self.w.writeAll(")");
        }
        try self.w.writeAll("]");
        if (fixed) try self.w.writeAll(")");
    }

    /// Whether `part`, an element of `base` at `index`, is a value of
    /// plain data that Zig would know at compile time: both are built
    /// only from constants (`isZigComptimeIn`), as in `table[0]` for a
    /// module constant `table`. Rig folds only the constant scalars it
    /// checks itself, so Zig must not fold the rest: a part of a constant
    /// is read through `rig.rt`, which keeps it a run-time value, as an
    /// inlined function's result is. A part that is itself an aggregate
    /// is left bare: what reads it, binds it, or matches it makes the
    /// run-time value (`isZigComptimeIn` in `emitBind`, `emitMatchSubject`).
    fn readsFixed(self: *Emitter, part: Sexp, base: Sexp, index: Sexp) bool {
        return !self.keep_comptime and self.isScalarPart(part) and isZigComptimeIn(self, base, 0) and isZigComptimeIn(self, index, 0);
    }

    /// The start of a `value` read as a run-time value (`rig.rt`), when
    /// `fixed`: a scalar is given its type first, since a literal alone
    /// is a compile-time integer or float, which `rig.rt` would keep.
    fn openFixed(self: *Emitter, fixed: bool, value: Sexp) Error!void {
        if (!fixed) return;
        try self.w.writeAll(rt(.rt) ++ "(");
        if (!self.isScalarPart(value)) return;
        const t = self.typeOf(value).?;
        const types = self.facts.types;
        try self.writeAsOpen(switch (types.get(t)) {
            .int_literal => types.int_id,
            .float_literal => types.float_id,
            else => t,
        });
    }

    fn closeFixed(self: *Emitter, fixed: bool, value: Sexp) Error!void {
        if (!fixed) return;
        try self.w.writeAll(if (self.isScalarPart(value)) "))" else ")");
    }

    /// `part`'s type is a number or a `Bool`, or an optional of one: what
    /// an operator can fail on once Zig knows it.
    fn isScalarPart(self: *Emitter, part: Sexp) bool {
        var t = self.peelViews(self.typeOf(part) orelse return false);
        while (true) switch (self.facts.types.get(t)) {
            .optional => |inner| t = inner,
            .int, .float, .int_literal, .float_literal, .bool, .slot => return true,
            else => return false,
        };
    }

    /// Whether place `e` is reached through a read view or a shared
    /// handle, whose value is read-only: an element on the way is
    /// reached through `constSlot`.
    fn throughReadView(self: *Emitter, e: Sexp) bool {
        var p = e;
        while (true) {
            if (p.isKind(.read)) return true;
            if (self.typeOf(p)) |t| switch (self.facts.types.get(t)) {
                .read_view, .shared => return true,
                else => {},
            };
            if (!p.isKind(.member) and !p.isKind(.index)) return false;
            p = ir.get(p, .object);
        }
    }

    /// Whether element `e` is read where it is rather than copied
    /// (`copiesElem`). (No element holds a Cell by value: a Cell lives
    /// only behind a shared handle.)
    fn elemInPlace(self: *Emitter, e: Sexp) bool {
        if (self.typeOf(e) == null) return false;
        return !self.facts.node(.copiesElem, e);
    }

    /// The object `base` of an index, emitted `how` the index needs it. A
    /// shared handle is read through its value, as a member read reaches
    /// through it (`writeReach`).
    fn emitIndexBase(self: *Emitter, base: Sexp, base_ty: ?TypeId, how: enum { expr, bare, address }) Error!void {
        if (base_ty) |t| if (self.facts.types.get(self.peelViews(t)) == .shared) {
            if (how == .address) try self.w.writeAll("&");
            try self.emitMemberBase(base, t);
            return self.writeReach(t);
        };
        // A generic view of an array (`rig.ReadView([n]T)`, a pointer
        // or a copy as the instance decides) is indexed as it is: indexing
        // a copy of the whole array would view its element in the copy.
        if (how == .expr and base == .src) if (self.localOf(base)) |local| if (local.is_ptr and local.ty != null and self.genericReadView(local.ty.?) != null) {
            return self.w.writeAll(local.zig_name);
        };
        // A value that branches is indexed where the leaf it takes is, but
        // for plain data an index may change, copied before it runs.
        if (try self.reachesLeaf(base)) return self.emitMemberBase(base, base_ty);
        if (base_ty != null and try self.copiedBase(base)) {
            if (how == .address) try self.w.writeAll("&");
            try self.writeAsOpen(base_ty.?);
            try self.emitExpr(base);
            return self.w.writeAll(")");
        }
        switch (how) {
            .expr => try self.emitBaseExpr(base),
            .bare => try self.emitBare(base),
            .address => try self.emitAddressOf(base),
        }
    }

    /// `base` where a postfix follows it: a value that branches, moved
    /// (`<(a if c else b)`), is emitted as Zig's `if`, which a postfix
    /// would not reach whole, so it is parenthesized.
    fn emitBaseExpr(self: *Emitter, base: Sexp) Error!void {
        const parens = movesCompound(base);
        if (parens) try self.w.writeAll("(");
        try self.emitExpr(base);
        if (parens) try self.w.writeAll(")");
    }

    /// `xs[a..b]` → `rig.slice(items, a, b)`, which checks the bounds;
    /// `xs[a..]` → `rig.slice(items, a, null)`. An array is sliced in
    /// place, through its address; a List through its items.
    fn emitSlice(self: *Emitter, slice: Sexp, base: Sexp, base_ty: ?TypeId, range: Sexp) Error!void {
        self.place_chain = false;
        const writes = self.isWriteSliceExpr(slice);
        const ty = self.peelViews(base_ty orelse return self.unsupported(base, "a slice of an untyped value"));
        // A slice of text ends on rune boundaries (`rig.textSlice`); the
        // standard library's slices are its own algorithms', which read
        // bytes that are not UTF-8 as Go does, and so may code in `raw`.
        const text = !writes and !self.facts.is_std and self.raw_depth == 0 and (self.stringReach(ty) != null or switch (self.facts.types.get(ty)) {
            .string_view, .static => true,
            else => false,
        });
        // An end the proofs pass found a rune boundary is not tested
        // (`rig.textSliceProven`).
        const runes = if (text) self.provenOf(slice) else facts.Proven{};
        const on_runes = runes.lower or runes.upper;
        try self.w.writeAll(if (writes) rt(.sliceMut) ++ "(" else if (on_runes) rt(.textSliceProven) ++ "(" else if (text) rt(.textSlice) ++ "(" else rt(.slice) ++ "(");
        // A constant is sliced where it is stored, not through a copy.
        const saved_rt = self.rt_names;
        self.rt_names = false;
        if (self.isListTy(ty)) {
            try self.emitBaseExpr(base);
            try self.w.writeAll(".items()");
        } else if (self.stringReach(ty)) |reach| {
            try self.emitBaseExpr(base);
            try self.w.print("{s}.bytes()", .{reach});
        } else if (self.facts.types.get(ty) == .array) {
            // A read slice only reads through: a List element on the way
            // is reached through a read-only slot.
            const saved_read = self.read_place;
            self.read_place = !writes;
            try self.emitAddressOf(base);
            self.read_place = saved_read;
        } else try self.emitBare(base);
        self.rt_names = saved_rt;
        // An open start is 0; an open end, `null`, is the length. An
        // inclusive end is one past its bound (`rig.through`).
        for ([2]Sexp{ ir.@"..".left(range), ir.@"..".right(range) }, [2][]const u8{ "0", "null" }, [2]bool{ false, rig.isInclusive(range) }) |bound, open, through| {
            try self.w.writeAll(if (through) ", " ++ rt(.through) ++ "(" else ", ");
            if (bound == .nil) try self.w.writeAll(open) else try self.emitBare(bound);
            if (through) try self.w.writeAll(")");
        }
        if (on_runes) try self.w.print(", .{{ .lo = {}, .hi = {} }}", .{ runes.lower, runes.upper });
        try self.w.writeAll(")");
    }

    /// `(member obj name)`. A shared handle auto-dereferences through
    /// `.value`; `.len` of an array, slice, string, or List is an `Int`.
    fn emitMember(self: *Emitter, sexp: Sexp) Error!void {
        return self.emitMemberNamed(sexp, self.srcText(ir.Member.name(sexp)));
    }

    /// Member `sexp` read as `field`: the member's own name, or `len` for
    /// the length `is_empty()` compares.
    fn emitMemberNamed(self: *Emitter, sexp: Sexp, field: []const u8) Error!void {
        const obj = ir.Member.object(sexp);
        const obj_ty = self.typeOf(obj);
        // `U8.max`, `F64.min`: a number type's limit.
        if (self.facts.intLimit(sexp)) |limit| return self.emitIntConstant(sexp, limit.v);
        const number_type = if (obj.isKind(.member))
            (if (self.facts.node(.moduleMemberSym, obj)) |m| m.kind == .type_alias else false)
        else
            obj == .src and if (self.facts.node(.symbolOf, obj)) |id| self.facts.symbols.items[id].kind == .type_alias else facts.syntax.isNumericTypeName(self.srcText(obj));
        if (number_type) if (self.typeOf(sexp)) |t| if (self.facts.types.get(t) == .float) {
            try self.writeAsOpen(t);
            try self.w.writeAll(if (std.mem.eql(u8, field, "min")) "-std.math.floatMax(" else if (std.mem.eql(u8, field, "nan")) "std.math.nan(" else if (std.mem.eql(u8, field, "inf")) "std.math.inf(" else "std.math.floatMax(");
            try self.emitTypeTy(t);
            return self.w.writeAll("))");
        };
        // `e.text`: the name of a plain enum value's variant.
        if (self.facts.node(.isEnumText, sexp)) {
            try self.w.writeAll(rt(.enumText) ++ "(");
            try self.emitMemberBase(obj, obj_ty);
            if (obj_ty) |t| try self.writeReach(t);
            return self.w.writeAll(")");
        }
        // `E.name` of an error set.
        if (self.facts.node(.isErrorMember, sexp)) return self.writeErrorMemberValue(self.typeOf(sexp) orelse return self.unsupported(sexp, "an untyped error"), field, sexp);
        // `Shape.dot` of an enum with payloads names the tag; the value
        // is the union holding it.
        if (obj_ty == null and self.facts.node(.isTypeCallee, obj)) if (self.typeOf(sexp)) |t| if (self.hasPayloadVariants(t)) {
            try self.writeAsOpen(t);
            try self.emitMemberBase(obj, obj_ty);
            return self.w.print(".{f})", .{ident(field)});
        };
        if (std.mem.eql(u8, field, "len") and obj_ty != null and self.isCellListTy(obj_ty.?)) {
            try self.emitCellPtr(obj);
            return self.w.writeAll(".listLen()");
        }
        // `?s.f.is_empty()`: the self, a read view of a String place, is
        // emitted as the place (`emitMemberBase`), so its length is the
        // place's own.
        if (std.mem.eql(u8, field, "len") and obj.isKind(.read)) if (self.typeOf(ir.Read.operand(obj))) |place_ty| if (self.facts.layout(.unwrapAccess, place_ty) == self.facts.types.string_id) {
            try self.emitMemberBase(ir.Read.operand(obj), place_ty);
            try self.writeReach(place_ty);
            return self.w.writeAll(".length()");
        };
        if (std.mem.eql(u8, field, "len") and obj_ty != null and self.facts.layout(.unwrapAccess, obj_ty.?) == self.facts.types.string_id) {
            try self.emitMemberBase(obj, obj_ty);
            try self.writeReach(obj_ty.?);
            return self.w.writeAll(".length()");
        }
        // The length of a List, a slice, or an array (`rig.lenOf`, which
        // tests it only where it is not held below `max_len`).
        if (std.mem.eql(u8, field, "len") and obj_ty != null and self.hasLen(obj_ty.?)) {
            try self.w.writeAll(rt(.lenOf) ++ "(");
            try self.emitMemberBase(obj, obj_ty);
            // A view of a view (`!?List[Int]`) is reached to the last.
            try self.writeReach(obj_ty.?);
            return self.w.writeAll(")");
        }
        // The length of an array or List behind a shared handle or a box.
        if (std.mem.eql(u8, field, "len") and obj_ty != null and self.hasLenReached(obj_ty.?)) {
            try self.w.writeAll(rt(.lenOf) ++ "(");
            try self.emitMemberBase(obj, obj_ty);
            try self.writeReach(obj_ty.?);
            return self.w.writeAll(")");
        }
        // An imported constant is read at run time, like a local one.
        if (self.rt_names and !self.keep_comptime and self.isModuleValue(obj, sexp)) {
            try self.w.writeAll(rt(.rt) ++ "(");
            try self.writeModuleZig(self.facts.moduleOf(self.facts.node(.symbolOf, obj).?).?);
            return self.w.print(".{f})", .{ident(field)});
        }
        // A field of a value built of constants is a run-time value
        // (`readsFixed`).
        const fixed = obj_ty != null and !self.place_chain and !self.keep_comptime and !self.isModuleValue(obj, sexp) and
            self.isScalarPart(sexp) and isZigComptimeIn(self, obj, 0);
        if (fixed) try self.w.writeAll(rt(.rt) ++ "(");
        try self.emitReached(sexp, field);
        try self.w.print(".{f}", .{ident(field)});
        if (fixed) try self.w.writeAll(")");
    }

    /// The value member `sexp`, read as `field`, is a member of: its
    /// object reached through each view, shared handle, and box its type
    /// holds (`writeReach`), as a field or method is reached through
    /// it, or taken out of each box for a method that consumes it.
    fn emitReached(self: *Emitter, sexp: Sexp, field: []const u8) Error!void {
        const obj = ir.Member.object(sexp);
        const obj_ty = self.typeOf(obj);
        try self.emitMemberBase(obj, obj_ty);
        const t = obj_ty orelse return;
        if (self.isBoxMethod(sexp, t, field)) return;
        // A consuming method of an owned box's value takes the value
        // out of each box, which is freed.
        if (self.facts.layout(.boxedType, t) != null and self.facts.layout(.boxedNominal, t) != null and self.facts.layout(.methodSelfMode, .{ t, field }) == .value) {
            var b = t;
            while (self.facts.layout(.boxedType, b)) |inner| : (b = inner) try self.w.writeAll(".unbox()");
        } else try self.writeReach(t);
    }

    /// `.value` for each shared handle and box that member access on a
    /// `ty` reaches through (`sema.unwrapAccess`). A box's `.value` is a
    /// pointer, so a handle it holds is dereferenced before its own.
    fn writeReach(self: *Emitter, ty: TypeId) Error!void {
        var t = ty;
        var ptr = false;
        while (true) switch (self.facts.types.get(t)) {
            .read_view, .write_view => |inner| {
                // A view held in a box, or viewed itself (an element of a
                // `List[?T]` written in place, a `!?T`), is a pointer,
                // which the pointer before it reaches; it points at the
                // viewed value, and Zig follows only the last pointer.
                if (ptr and self.isPtrViewTy(t)) try self.w.writeAll(".*");
                const viewed_view = switch (self.facts.types.get(inner)) {
                    .read_view, .write_view => true,
                    else => false,
                };
                ptr = ptr or (viewed_view and self.isPtrViewTy(t));
                t = inner;
            },
            .shared => |inner| {
                try self.w.writeAll(if (ptr) ".*.value" else ".value");
                t = inner;
                ptr = false;
            },
            else => {
                t = self.facts.layout(.boxedType, t) orelse break;
                try self.w.writeAll(".value");
                ptr = true;
            },
        };
    }

    /// `b.unbox` called: the box's own method, which comes before its
    /// value's methods. A data field of the value named `unbox` is read
    /// through the box.
    fn isBoxMethod(self: *Emitter, member: Sexp, ty: TypeId, name: []const u8) bool {
        if (self.facts.layout(.boxedType, self.facts.layout(.unwrapReadAccess, ty)) == null or !std.mem.eql(u8, name, "unbox")) return false;
        if (self.facts.layout(.lookupDataFieldConst, .{ ty, name }) == null) return true;
        const t = self.typeOf(member) orelse return true;
        return self.facts.layout(.fnType, t) != null;
    }

    /// `module.name` naming a constant (not a function or a type).
    fn isModuleValue(self: *Emitter, obj: Sexp, member: Sexp) bool {
        if (obj != .src) return false;
        const id = self.facts.node(.symbolOf, obj) orelse return false;
        if (self.facts.symbols.items[id].kind != .module) return false;
        const ty = self.typeOf(member) orelse return false;
        return self.facts.layout(.fnType, ty) == null;
    }

    /// The object of a member access. View sigils on a self are
    /// implicit in Zig's method call syntax; pointers to structs
    /// auto-dereference.
    fn emitMemberBase(self: *Emitter, obj: Sexp, obj_ty: ?TypeId) Error!void {
        const o = viewedPlace(obj);
        // A place given a write view is reached to write, whatever reads the
        // call's result: its own `!` decides, as `emitViewAddress`'s does.
        const saved_read = self.read_place;
        defer self.read_place = saved_read;
        if (obj.isKind(.write)) self.read_place = false;
        // The type of the value reached, which a view of it (`!mk()`, a
        // view of the value it reaches) is not.
        const o_ty = if (sameNode(o, obj)) obj_ty else self.typeOf(o);
        if (self.place_chain and o.isKind(.index) and self.facts.node(.instanceOf, o) == null) return self.emitIndex(o, true);
        // A field or element given a write view (`!v[i].bump()`) is changed
        // in place, reached through the element's slot, unless it was
        // hoisted to run before the arguments.
        if (obj.isKind(.write) and (o.isKind(.index) or o.isKind(.member)) and self.hoistedOf(o) == null) return self.emitPlace(o);
        // `Pair[Int, ?String].make(...)`: the instance named.
        if (self.facts.node(.instanceOf, o)) |inst| if (inst == .type) return self.emitTypeTy(inst.type);
        // `Wrap.make(...)` of a generic type: the instance sema inferred.
        if (o == .src) if (self.facts.node(.symbolOf, o)) |id| if (self.facts.symbols.items[id].kind == .generic_type) {
            if (obj_ty) |t| return self.emitTypeTy(t);
        };
        // `m.Wrap.make(...)` of another module's generic type.
        if (o.isKind(.member) and self.facts.node(.isTypeCallee, o)) if (obj_ty) |t| if (self.facts.types.get(t) == .parameterized_nominal) return self.emitTypeTy(t);
        // `target.Arch.x86_64`: std.target names the built-in enums
        // `Arch`, `Os`, and `Feature` by aliases its Zig file does not
        // declare (`resolve.addTargetEnum`), so the enum is named itself.
        if (o.isKind(.member)) if (self.facts.node(.moduleMemberSym, o)) |m| if (m.kind == .type_alias) switch (self.facts.types.get(m.ty)) {
            .nominal => |r| if (r == self.facts.builtins.arch or r == self.facts.builtins.os or r == self.facts.builtins.feature) return self.emitTypeTy(m.ty),
            else => {},
        };
        if (o == .src) if (self.localOf(o)) |local| {
            if (local.is_ptr and obj_ty != null and self.isStructLike(obj_ty.?)) return self.w.writeAll(local.zig_name);
            return self.writeLocalPlace(local);
        };
        // A value that branches, read where its leaves are, is reached
        // through the address of the leaf it takes, never a copy.
        // Zig reaches a field through a pointer to a struct, but not
        // through one to a handle (`reachesHandle`).
        if (try self.reachesLeaf(o)) {
            if (self.hoistedOf(o)) |h| try self.w.writeAll(h.name) else try self.emitLeafPtr(o, self.typeOf(o).?);
            if (self.reachesHandle(self.typeOf(o))) try self.w.writeAll(".*");
            return self.derefToHandle(self.typeOf(o));
        }
        // A value that branches is read as its Rig type: Zig would take
        // a field of each branch's own type (a literal's, a `?String`'s);
        // a self evaluated first is read where it was kept. One its
        // statement's slot keeps (`sema.dropsTemp`), given a write view
        // (`sema.writesTemp`) or not, is reached in the slot (below),
        // which has that type, never in a copy: a change through it is
        // the temporary's own, which its drop sees.
        if (!self.facts.node(.writesTemp, o) and !self.dropsTemp(o)) if (o.isKind(.@"if") or o.isKind(.match) or o.isKind(.@"??") or o.isKind(.@"catch") or try self.copiedBase(o)) if (o_ty) |t| {
            if (self.hoistedOf(o)) |h| if (h.flag.len == 0) {
                try self.w.writeAll(h.name);
                return self.derefToHandle(t);
            };
            try self.writeAsOpen(t);
            try self.emitExpr(o);
            try self.w.writeAll(")");
            return self.derefToHandle(t);
        };
        // A moved or cloned temporary is written as the value it moves
        // (`(<User(age: 5)).age`), a struct literal Zig reads a field of
        // only in parentheses.
        const shown = if (o.isKind(.move)) ir.Move.operand(o) else if (o.isKind(.clone)) ir.get(o, .operand) else o;
        const needs_parens = movesCompound(o) or if (shown.kind()) |h| switch (h) {
            .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .neg, .not, .propagate, .call, .array => true,
            else => false,
        } else false;
        if (needs_parens) try self.w.writeAll("(");
        try self.emitExpr(o);
        if (needs_parens) try self.w.writeAll(")");
        // A call yielding a view held by pointer: Zig reaches a field
        // through a pointer to a struct, but not through one to a handle.
        if (o.isKind(.call) and o_ty != null and self.isPtrViewTy(o_ty.?) and !self.isStructLike(o_ty.?)) try self.w.writeAll(".*");
    }

    /// Whether `e`, an element's base, is copied before the index runs:
    /// the recorded decision (`lower.copiedBase`), but for one its statement
    /// has evaluated already.
    fn copiedBase(self: *Emitter, e: Sexp) Error!bool {
        return self.hoistedOf(e) == null and (self.lowered.?.answersOf(e) orelse return false).copied_base;
    }

    /// Whether `e` is reached where its leaves are: the recorded decision
    /// (`lower.reachesLeaf`).
    fn reachesLeaf(self: *Emitter, e: Sexp) Error!bool {
        return (self.lowered.?.answersOf(e) orelse return self.unsupported(e, "a value no checker decided how to reach")).reaches_leaf;
    }

    /// The address of the value `e`, of type `ty`, takes: for a value
    /// that branches, the address of the leaf it takes,
    /// `(if (c) &a else &b)` for `a if c else b`, and for `o ?? d`,
    /// `e catch d`, `o?`, and `e!`, the address of the payload where it
    /// is, `(if (o) |*v| v else &d)`, walked as `lower.leafStep` says. A
    /// place is reached where it is, a value kept in its statement's slot
    /// there, and a jump leaves. Any other value made here is a Zig
    /// temporary of the expression, which may be constant: nothing
    /// changes it (a Cell lives only behind a shared handle).
    fn emitLeafPtr(self: *Emitter, e: Sexp, ty: TypeId) Error!void {
        switch ((try self.answers(e)).leaf_step orelse return self.unsupported(e, "a value reached by address that no checker walked")) {
            .@"if" => {
                try self.w.writeAll("(");
                try self.emitIfYieldAs(e, .leaf_ptr, ty);
                return self.w.writeAll(")");
            },
            .fallback => {
                const holder = if (e.isKind(.@"??")) ir.@"??".left(e) else ir.Catch.value(e);
                const v = try self.hiddenStorage(e, .leaf, .pointer, .next);
                const routed = e.isKind(.@"??") and self.routedOptional(self.typeOf(holder));
                // A catch of a call that may fail with fields holds its
                // slot in a block around the `if`; the value it reaches is
                // kept in the statement's slot, outside the block.
                const slot = if (e.isKind(.@"catch")) try self.openCatchSlot(holder) else null;
                defer if (slot) |sl| {
                    self.fail_slot = sl.saved;
                };
                try self.w.writeAll(if (routed) "(if (" ++ rt(.somePtr) ++ "(&" else "(if (");
                try self.emitPayloadHolder(holder);
                try self.w.print("{s} |{s}{s}| {s} else ", .{ if (routed) "))" else ")", if (routed) "" else "*", v, v });
                if (e.isKind(.@"??")) {
                    try self.emitLeafPtr(ir.@"??".right(e), ty);
                    return self.w.writeAll(")");
                }
                const name = ir.Catch.name(e);
                const handler = ir.Catch.handler(e);
                const sym: ?SymbolId = if (name != .nil) self.facts.node(.symbolOf, name) else null;
                if (sym != null and self.facts.layout(.isUsed, sym.?)) {
                    const tmp = try self.hiddenStorage(e, .error_value, .owned, .next);
                    try self.w.print("|{s}| ", .{tmp});
                    try self.pushScope();
                    const binding = try self.catchBinding(sym.?, name, tmp, if (slot) |sl| sl.name else null);
                    try self.emitYieldBlock(handler, binding, ty, .leaf_ptr);
                    try self.popScope();
                } else if (slot) |sl| {
                    // A catch that binds no error drops its fields first.
                    try self.w.print("|{s}_c| if (" ++ rt(.dropFailure) ++ "({s}_c, &{s})) ", .{ sl.name, sl.name, sl.name });
                    try self.emitYieldBlock(handler, .{}, ty, .leaf_ptr);
                    try self.w.writeAll(" else unreachable");
                } else {
                    try self.w.writeAll("|_| ");
                    try self.emitYieldBlock(handler, .{}, ty, .leaf_ptr);
                }
                try self.w.writeAll(")");
                if (slot != null) try self.w.writeAll("; })");
            },
            .unwrap => {
                const operand = if (e.isKind(.propagate)) ir.Propagate.value(e) else ir.PropagateNone.value(e);
                const v = try self.hiddenStorage(e, .leaf, .pointer, .next);
                if (e.isKind(.propagate)) {
                    // `e!` reached by address gives its call this
                    // function's slot, as a `!` anywhere does.
                    const saved = self.fail_slot;
                    defer self.fail_slot = saved;
                    const fails_out = self.failsWithFieldsCall(operand);
                    if (fails_out and self.fun.has_out) self.fail_slot = .{ .call = operand, .expr = self.fun.out_name };
                    try self.w.writeAll("(if (");
                    const own = if (fails_out and !self.fun.has_out) try self.openCatchSlot(operand) else null;
                    try self.emitPayloadHolder(operand);
                    try self.closeCatchSlot(own);
                    return self.w.print(") |*{s}| {s} else |__rig_failed| return __rig_failed)", .{ v, v });
                }
                const routed = self.routedOptional(self.typeOf(operand));
                try self.w.writeAll(if (routed) "(if (" ++ rt(.somePtr) ++ "(&" else "(if (");
                try self.emitPayloadHolder(operand);
                try self.w.print("{s} |{s}{s}| {s} else ", .{ if (routed) "))" else ")", if (routed) "" else "*", v, v });
                try self.writeReturnNone();
                return self.w.writeAll(")");
            },
            .jump => return self.emitExpr(e),
            .place, .part, .view => {
                const saved = self.read_place;
                defer self.read_place = saved;
                self.read_place = true;
                return self.emitAddressOf(e);
            },
            .literal => {
                // An absent optional, whose payload no branch captures,
                // so nothing writes through its address.
                if (self.facts.node(.isNoneLeaf, e)) {
                    try self.w.writeAll(rt(.noneAt) ++ "(");
                    try self.emitTypeTy(ty);
                    return self.w.writeAll(")");
                }
                try self.zigTemporary(e);
                try self.w.writeAll("&");
                try self.writeAsOpen(ty);
                try self.emitBare(e);
                return self.w.writeAll(")");
            },
            .made => {
                // A value kept in its statement's slot is reached there.
                if (self.dropsTemp(e)) {
                    try self.w.writeAll("&(");
                    try self.emitBare(e);
                    return self.w.writeAll(")");
                }
                try self.zigTemporary(e);
                try self.w.writeAll("&");
                try self.writeAsOpen(ty);
                try self.emitBare(e);
                return self.w.writeAll(")");
            },
        }
    }

    /// The optional type of `a ?? b` (`e`) whose fallback is a `T?` like
    /// `a`, so the value is one too, where it goes through the helpers;
    /// null for any other.
    fn optionalFallback(self: *Emitter, e: Sexp) ?TypeId {
        const result = self.typeOf(e) orelse return null;
        const inner = switch (self.facts.types.get(result)) {
            .optional => |inner| inner,
            else => return null,
        };
        if (!self.routesPayload(inner)) return null;
        const held = self.typeOf(ir.@"??".left(e)) orelse return null;
        // A payload copied out of the view it is gives the value it views
        // (`rig.copiedOut`, a Zig `?T`).
        if (self.facts.node(.copiesPayload, e)) return if (self.sameValue(self.facts.layout(.payloadViewed, held) orelse return null, inner)) result else null;
        return switch (self.facts.types.get(self.peelViews(held))) {
            .optional => |payload| if (self.sameValue(payload, inner)) result else null,
            else => null,
        };
    }

    /// Whether a value of type `held` is a `ty` in the emitted program:
    /// it is one, or it is a read view of a word-sized `ty`, which is a
    /// copy of it (`sema.wordBits`).
    fn sameValue(self: *Emitter, held: TypeId, ty: TypeId) bool {
        if (held == ty) return true;
        return switch (self.facts.types.get(held)) {
            .read_view => |viewed| viewed == ty and self.facts.wordSized(ty),
            else => false,
        };
    }

    /// `fallback`, the `b` of `a ?? b` or `a catch b` (`form`): where the
    /// form gives the view `a` holds by pointer, the pointer `b` is, also
    /// where what reads the form follows a name to the value it views.
    fn emitFallback(self: *Emitter, fallback: Sexp, form: Sexp) Error!void {
        if (self.typeOf(form)) |t| {
            if (self.yieldsPointer(fallback, t)) return self.emitWriteViewPtr(fallback);
            // A `none` has the form's optional type, as a branch's does
            // (`emitValueAs`): Zig would give `null` a type of its own,
            // which a read of the form by address does not share.
            if (self.facts.node(.isNoneLeaf, fallback) and self.facts.types.get(t) == .optional and !self.routesPayload(self.facts.types.get(t).optional)) {
                try self.writeAsOpen(t);
                return self.w.writeAll("null)");
            }
        }
        try self.emitValue(fallback, true);
    }

    /// The optional type of `a catch b` (`e`) whose handler is a `T?` and
    /// whose value succeeds with a `T`, which Zig would lift into it, where
    /// it goes through the helpers; null for any other.
    fn optionalHandler(self: *Emitter, e: Sexp) ?TypeId {
        const result = self.typeOf(e) orelse return null;
        const inner = switch (self.facts.types.get(result)) {
            .optional => |inner| inner,
            else => return null,
        };
        if (!self.routesPayload(inner)) return null;
        const held = self.typeOf(ir.Catch.value(e)) orelse return null;
        // A payload copied out of the view it is gives the value it views.
        if (self.facts.node(.copiesPayload, e)) return if (self.facts.layout(.payloadViewed, held) == inner) result else null;
        return switch (self.facts.types.get(held)) {
            .fallible => |payload| if (self.sameValue(payload.ok, inner)) result else null,
            else => null,
        };
    }

    /// `return null` from the function being emitted, whose result is
    /// an optional: `none` packed into it where it goes through the
    /// helpers.
    fn writeReturnNone(self: *Emitter) Error!void {
        if (self.fun.return_ty) |r| {
            const o = self.unwrapFallible(r);
            if (self.facts.types.get(o) == .optional and self.routesPayload(self.facts.types.get(o).optional)) {
                try self.w.writeAll("return " ++ rt(.pack) ++ "(");
                try self.emitTypeTy(o);
                return self.w.writeAll(", null)");
            }
        }
        try self.w.writeAll("return null");
    }

    /// `holder`, the operand of `a ?? b` or `a catch b` (`form`): as it
    /// is, or, where the form copies the value its payload views out
    /// (`Facts.copiesPayload`), `rig.copiedOut(T, holder)`, which gives
    /// the payload the `T` its view holds or points at.
    fn emitFallbackHolder(self: *Emitter, form: Sexp, holder: Sexp) Error!void {
        if (!self.facts.node(.copiesPayload, form)) return self.emitExpr(holder);
        const ty = self.typeOf(holder) orelse return self.unsupported(holder, "an untyped optional");
        const viewed = self.facts.layout(.payloadViewed, ty) orelse return self.unsupported(holder, "a payload copied out of no view");
        try self.w.writeAll(rt(.copiedOut) ++ "(");
        try self.emitTypeTy(viewed);
        try self.w.writeAll(", ");
        // An optional that goes through the helpers (`rig.WordOpt`) is
        // read as the Zig `?T` `rig.some` gives.
        const some = try self.openSome(holder);
        try self.emitExpr(holder);
        try self.closeSome(some);
        try self.w.writeAll(")");
    }

    /// The optional or fallible value `e`, whose payload a branch takes
    /// by address (`emitLeafPtr`), as an lvalue where it can be: a place
    /// where it is, so the payload captured by pointer is the place's
    /// own; a value that branches at the leaf it takes; a value its
    /// statement's slot keeps there.
    fn emitPayloadHolder(self: *Emitter, e: Sexp) Error!void {
        const ty = self.typeOf(e) orelse return self.unsupported(e, "an untyped optional");
        switch ((try self.answers(e)).leaf_step orelse return self.unsupported(e, "a value reached by address that no checker walked")) {
            .@"if", .fallback, .unwrap, .place, .part, .literal => {
                try self.w.writeAll("(");
                try self.emitLeafPtr(e, ty);
                return self.w.writeAll(").*");
            },
            // The payload is captured by address where Zig holds it.
            .made => if (!self.dropsTemp(e)) {
                try self.zigTemporary(e);
            },
            // A view of an optional or fallible value whose payload is read
            // by address would hand over a resource or a value of a type
            // parameter from inside a view, which typecheck rejects: a
            // payload captured from a view has no storage a fact names.
            .view => return self.unsupported(e, "a payload captured by address from a view"),
            .jump => {},
        }
        try self.emitBare(e);
    }

    /// `$builtin(args)`. Arguments that name Rig types are spelled as Zig
    /// types. A builtin call as Zig names it. `@fromBackingInt` takes the enum's
    /// backing integer type exactly, an unsigned one, so its operand, any
    /// integer, goes through `@intCast` (checked in safe builds, as the
    /// tag is; `openUnsignedCast`).
    fn emitBuiltin(self: *Emitter, sexp: Sexp) Error!void {
        if (std.mem.eql(u8, self.srcText(ir.Builtin.name(sexp)), "variants")) return self.emitVariants(sexp);
        if (std.mem.eql(u8, self.srcText(ir.Builtin.name(sexp)), "name")) return self.emitNameQuery(sexp);
        if (std.mem.eql(u8, self.srcText(ir.Builtin.name(sexp)), "plain")) return self.emitPlainTest(sexp);
        if (std.mem.eql(u8, self.srcText(ir.Builtin.name(sexp)), "embed")) {
            // The file's copy in the package, which the module, a file at
            // the package's top, reaches by its place (`Package`), held at
            // 16 bytes where the runtime can (`rig.Embed`): the assembler
            // reads it by its absolute path, `rig` writing the package's
            // directory for `embed_dir_mark`.
            const place = self.facts.embedPlace(sexp) orelse return self.unsupported(sexp, "a `$embed` whose file was not found");
            const p = std.zig.fmtString(place);
            try self.w.print("@as([]const u8, if (" ++ rt(.embeds_aligned) ++ ") " ++ rt(.Embed) ++ "(@This(), @embedFile(\"{f}\").len, \"", .{p});
            try self.w.writeAll(embed_dir_mark);
            return self.w.print("{f}\").bytes else @embedFile(\"{f}\"))", .{ p, p });
        }
        const name = zigBuiltinName(self.srcText(ir.Builtin.name(sexp)));
        const cast = std.mem.eql(u8, name, "fromBackingInt");
        try self.w.print("@{s}(", .{name});
        const args = ir.Builtin.args(sexp);
        const through = if (cast and args.len == 1) try self.openUnsignedCast(args[0], self.typeOf(args[0]), null) else false;
        if (cast and args.len != 1) try self.w.writeAll("@intCast(");
        for (args, 0..) |a, i| {
            if (i > 0) try self.w.writeAll(", ");
            if (self.isTypeArg(sexp, a)) try self.emitTypeTy(self.typeOf(a).?) else try self.emitBare(a);
        }
        if (cast) try self.closeUnsignedCast(through);
        try self.w.writeAll(")");
    }

    /// `$variants(T)`: `[N]T{ T.a, T.b }`, the variants in order.
    fn emitVariants(self: *Emitter, sexp: Sexp) Error!void {
        const arr = self.typeOf(sexp) orelse return self.unsupported(sexp, "an untyped `$variants`");
        const elem = switch (self.facts.types.get(arr)) {
            .array => |a| a.elem,
            else => return self.unsupported(sexp, "`$variants` of this type"),
        };
        const decl = self.facts.nominalDecl(elem) orelse return self.unsupported(sexp, "`$variants` of this type");
        try self.w.writeAll("(");
        try self.emitTypeTy(arr);
        try self.w.writeAll("{ ");
        var first = true;
        for (decl.symbol().fields orelse &.{}) |f| {
            if (!f.is_variant) continue;
            if (!first) try self.w.writeAll(", ");
            first = false;
            try self.emitTypeTy(elem);
            try self.w.print(".{f}", .{ident(f.name)});
        }
        try self.w.writeAll(" })");
    }

    /// `$plain(T)`: what the instance answers, as sema records it
    /// (`facts.plainTestBit`): a constant, or the bits the generic takes,
    /// which Zig knows when it compiles, so a condition that tests it
    /// compiles its guarded code only where it holds.
    fn emitPlainTest(self: *Emitter, sexp: Sexp) Error!void {
        const args = ir.Builtin.args(sexp);
        if (args.len != 1) return self.unsupported(sexp, "a `$plain` without one type argument");
        const of = if (args[0].isKind(.builtin) and ir.Builtin.args(args[0]).len >= 1) ir.Builtin.args(args[0])[0] else args[0];
        const ty = self.typeOf(of) orelse return self.unsupported(sexp, "an untyped `$plain` argument");
        const bit = self.facts.plainTestBit(ty) orelse return self.unsupported(sexp, "a `$plain` no check recorded");
        // `$plain($type(x))` reads `x`, as `$size($type(x))` does, and is
        // still known when Zig compiles.
        if (!sameNode(of, args[0])) {
            try self.w.writeAll("(@TypeOf(");
            try self.emitBare(of);
            try self.w.writeAll(") == @TypeOf(");
            try self.emitBare(of);
            try self.w.writeAll(") and ");
            try self.writePlainBit(bit);
            return self.w.writeAll(")");
        }
        // A type of a type parameter answered for every instance alike
        // (`$plain(~T)`, never plain) still names the parameter, which
        // the generic may read nowhere else.
        if (bit == .known and self.facts.layout(.containsTypeVar, ty)) {
            const text = try self.typeText(ty);
            try self.w.print("({s} == {s} and ", .{ text, text });
            try self.writePlainBit(bit);
            return self.w.writeAll(")");
        }
        try self.writePlainBit(bit);
    }

    /// `$name(T)`: the type's name as sema's printer spells it, the
    /// string itself for a type known here. A type that holds a type
    /// parameter is spelled per instance: the printer's spelling, with
    /// each parameter named by `rig.typeName` from the module's table
    /// (`emitNamesTable`). Zig's `@typeName`, inside `raw`, is Zig's.
    fn emitNameQuery(self: *Emitter, sexp: Sexp) Error!void {
        const arg = ir.Builtin.args(sexp)[0];
        const of = if (arg.isKind(.builtin)) ir.Builtin.args(arg)[0] else arg;
        const ty = self.typeOf(of) orelse return self.unsupported(arg, "an untyped `$name` argument");
        const spelling = try self.facts.layout(.formatTypeMarked, .{ self.arena.allocator(), ty });
        // `$name($type(x))` reads `x`, as `$size($type(x))` does
        // (`@TypeOf(x)`), though its name is known: a binding read only
        // there is still used in the Zig.
        const of_value = arg.isKind(.builtin);
        if (of_value) {
            try self.w.writeAll("(blk: { _ = @TypeOf(");
            try self.emitBare(of);
            try self.w.writeAll("); break :blk ");
        }
        if (std.mem.findScalar(u8, spelling, facts.type_param_mark) == null) {
            try self.w.print("\"{s}\"", .{spelling});
        } else {
            self.uses_names = true;
            try self.w.writeAll("(comptime ");
            try self.writeSpelling(spelling, .concat, null);
            try self.w.writeAll(")");
        }
        if (of_value) try self.w.writeAll("; })");
    }

    /// A marked spelling (`sema.formatTypeMarked`) as Zig: its strings,
    /// and each type parameter as `how` writes it. `.concat` joins them
    /// with `++`, each parameter named by `rig.typeName`; `.parts` lists
    /// them in a tuple, each parameter as itself, or, given the generic
    /// type `of`, as its index among that type's parameters. A type
    /// marked whole (`t` and its id) is written as its Zig type, and named
    /// so in `.concat`.
    fn writeSpelling(self: *Emitter, spelling: []const u8, how: enum { concat, parts }, of: ?SymbolId) Error!void {
        if (how == .parts) try self.w.writeAll(".{ ");
        var it = std.mem.splitScalar(u8, spelling, facts.type_param_mark);
        var i: usize = 0;
        var first = true;
        while (it.next()) |piece| : (i += 1) {
            const is_param = i % 2 == 1;
            if (!is_param and piece.len == 0) continue;
            if (!first) try self.w.writeAll(if (how == .concat) " ++ " else ", ");
            first = false;
            if (!is_param) {
                try self.w.print("\"{s}\"", .{piece});
                continue;
            }
            // `List[T, inline: n]`'s length: `InlineList`'s second argument.
            if (std.mem.eql(u8, piece, "n")) {
                try self.w.writeAll("1");
                continue;
            }
            if (piece[0] == 't') {
                const ty = std.fmt.parseInt(TypeId, piece[1..], 10) catch unreachable;
                if (how == .concat) try self.w.writeAll(rt(.typeName) ++ "(");
                try self.emitTypeTy(ty);
                if (how == .concat) try self.w.writeAll(", __rig_names)");
                continue;
            }
            const sym = std.fmt.parseInt(SymbolId, piece, 10) catch unreachable;
            if (of) |generic| {
                const params = self.facts.symbols.items[generic].type_params.?;
                try self.w.print("{d}", .{std.mem.findScalar(SymbolId, params, sym).?});
            } else if (how == .concat) {
                try self.w.writeAll(rt(.typeName) ++ "(");
                try self.writeTypeParam(sym);
                try self.w.writeAll(", __rig_names)");
            } else try self.writeTypeParam(sym);
        }
        if (how == .parts) try self.w.writeAll(" }");
    }

    /// `const __rig_names = .{ ... };`: what `rig.typeName` needs to name
    /// a type parameter's instance as this module writes it, every name
    /// from sema's printer: this module (`Facts.nameModule`), what each module
    /// it imports qualifies its types with, each built-in type, and the
    /// spelling of each of the runtime's generic types.
    fn emitNamesTable(self: *Emitter) Error!void {
        const ctx = self.facts;
        const a = self.arena.allocator();
        try self.w.print("\nconst __rig_names = .{{\n    .module = \"{s}\",\n    .imports = .{{\n", .{ctx.nameModule()});
        for (0..ctx.importCount()) |i| {
            const imp = ctx.importAt(i);
            // The first import of a module names it, as in the printer.
            const seen = for (0..i) |j| {
                if (ctx.importAt(j).module_id == imp.module_id) break true;
            } else false;
            if (!seen) try self.w.print("        .{{ \"{s}\", \"{s}.\" }},\n", .{ imp.facts.name, imp.local_name });
        }
        try self.w.writeAll("    },\n    .types = .{\n");
        for (try ctx.builtinTypes(a)) |t| {
            // `Symbol` names itself (`rig.typeName`), so a module that
            // writes no symbol need not import them.
            if (t == .symbol) continue;
            try self.w.writeAll("        .{ ");
            // `error` is a `rig.ErrorValue` (an error of any set, with its
            // fields).
            if (t == .any_error) try self.w.writeAll(rt(.ErrorValue)) else try self.emitBuiltinTy(t);
            try self.w.print(", \"{s}\" }},\n", .{try ctx.layout(.formatTypeValue, .{ a, t })});
        }
        for ([_]SymbolId{ ctx.builtins.endian.sym, ctx.builtins.arch.sym, ctx.builtins.os.sym, ctx.builtins.feature.sym, ctx.builtins.order.sym, ctx.builtins.printer.sym, ctx.builtins.hasher.sym }) |sym| {
            try self.w.writeAll("        .{ ");
            try self.writeNominalName(sym);
            try self.w.print(", \"{s}\" }},\n", .{try ctx.layout(.formatTypeValue, .{ a, facts.Type{ .nominal = ctx.refOf(sym) } })});
        }
        try self.w.writeAll("    },\n    .generics = .{\n");
        for (0..ctx.symbols.items.len) |i| {
            const sym: SymbolId = @intCast(i);
            // A box is named as a handle is, from its shape (`rig.typeName`).
            if (!ctx.isBuiltinGeneric(sym) or ctx.refOf(sym) == ctx.builtins.box) continue;
            try self.w.writeAll("        .{ ");
            try self.writeNominalName(sym);
            try self.w.writeAll(", ");
            try self.writeSpelling(try ctx.layout(.formatGenericSelfMarked, .{ a, sym }), .parts, sym);
            try self.w.writeAll(" },\n");
            if (ctx.refOf(sym) == ctx.builtins.list) {
                try self.w.writeAll("        .{ " ++ rt(.InlineList) ++ ", ");
                try self.writeSpelling(try ctx.layout(.formatInlineListMarked, a), .parts, sym);
                try self.w.writeAll(" },\n");
            }
        }
        try self.w.writeAll("    },\n};\n");
    }

    /// The Zig name of builtin `name`: Rig's type queries are Zig's
    /// under their own names (`$size` is `@sizeOf`); every other builtin
    /// is Zig's, as written.
    fn zigBuiltinName(name: []const u8) []const u8 {
        const rig_names = std.StaticStringMap([]const u8).initComptime(.{
            .{ "size", "sizeOf" }, .{ "align", "alignOf" }, .{ "name", "typeName" }, .{ "type", "TypeOf" },
        });
        return rig_names.get(name) orelse name;
    }

    /// Every argument of `@sizeOf`, `@alignOf`, and `@typeName` is a
    /// type, except `@TypeOf(x)`.
    fn isTypeArg(self: *Emitter, builtin: Sexp, a: Sexp) bool {
        if (a.isKind(.builtin)) return false;
        const name = zigBuiltinName(self.srcText(ir.Builtin.name(builtin)));
        return std.mem.eql(u8, name, "sizeOf") or std.mem.eql(u8, name, "alignOf") or std.mem.eql(u8, name, "typeName");
    }

    /// `*expr`: move `expr` into a new reference-counted box.
    fn emitShare(self: *Emitter, sexp: Sexp) Error!void {
        const inner = ir.Share.operand(sexp);
        if (inner.isKind(.lambda)) return self.emitOwnedClosure(inner);
        // `*Actor(x)`, `*Actor(x, mailbox: n)`: the runtime makes the
        // actor behind its first handle.
        if (self.facts.node(.isActorMake, inner)) {
            try self.w.writeAll(rt(.actor) ++ "(");
            try self.emitArgs(inner);
            if (ir.Call.args(inner).len == 1) try self.w.writeAll(", 64");
            return self.w.writeAll(")");
        }
        // `*Frozen(x)`: the runtime freezes `x` behind its first handle.
        if (self.facts.node(.isFrozenMake, inner)) {
            const value = ir.Call.args(inner)[0];
            const payload = self.facts.layout(.frozenValue, self.typeOf(inner) orelse return self.unsupported(inner, "an untyped frozen value")).?;
            try self.w.writeAll(rt(.frozen) ++ "(");
            try self.writeAsOpen(payload);
            try self.emitBare(value);
            return self.w.writeAll("))");
        }
        // `*Chan[T](n)`: the runtime makes the channel behind its first
        // handle.
        if (self.facts.node(.isChanMake, inner)) {
            const ty = self.typeOf(inner) orelse return self.unsupported(inner, "an untyped channel");
            try self.w.writeAll(rt(.chan) ++ "(");
            try self.emitTypeTy(self.facts.types.get(ty).parameterized_nominal.args[0]);
            try self.w.writeAll(", ");
            try self.emitArgs(inner);
            return self.w.writeAll(")");
        }
        // `*Actor.supervised(f, ...)`: the runtime makes the actor from
        // `f`, which it keeps, with each option or its default.
        if (self.facts.node(.isActorSupervised, inner)) {
            const args = ir.Call.args(inner);
            try self.w.writeAll(rt(.actorSupervised) ++ "(");
            try self.emitExpr(args[0]);
            for ([_][]const u8{ "mailbox", "restarts", "per" }, [_][]const u8{ "64", "-1", "0" }) |name, default| {
                try self.w.writeAll(", ");
                const given = for (args[1..]) |a| {
                    if (std.mem.eql(u8, self.srcText(ir.Kwarg.name(a)), name)) break ir.Kwarg.value(a);
                } else null;
                if (given) |v| try self.emitExpr(v) else try self.w.writeAll(default);
            }
            return self.w.writeAll(")");
        }
        // `*w` upgrading a weak handle: the runtime's `upgrade`, called on
        // a handle it reads where it stands; one it takes is dropped once
        // upgraded.
        if (self.facts.node(.upgradeOf, sexp)) |how| switch (how) {
            .reads => {
                try self.emitMemberBase(inner, self.typeOf(inner));
                return self.w.writeAll(".upgrade()");
            },
            .takes => {
                try self.w.writeAll(rt(.upgradeTaken) ++ "(");
                try self.emitBare(inner);
                return self.w.writeAll(")");
            },
        };
        const payload_ty: ?TypeId = if (self.typeOf(sexp)) |t| switch (self.facts.types.get(t)) {
            .shared => |p| p,
            else => null,
        } else null;
        try self.w.writeAll(rt(.shared) ++ "(");
        // A constructor call spells its own type: `rig.shared(Node{ ... })`.
        const typed = payload_ty != null and (try self.isConstructorCall(inner)) and
            if (self.typeOf(inner)) |inner_ty| inner_ty == payload_ty.? else false;
        const cast = payload_ty != null and !typed;
        if (cast) try self.writeAsOpen(payload_ty.?);
        try self.emitBare(inner);
        try self.w.writeAll(if (cast) "))" else ")");
    }

    // -------------------------------------------------------------------------
    // Value-position blocks and branches
    // -------------------------------------------------------------------------

    /// `(if cond then else)` as a value.
    fn emitIfExpr(self: *Emitter, sexp: Sexp) Error!void {
        return self.emitIfYieldAs(sexp, .value, self.typeOf(sexp));
    }

    /// `(if cond then else)` yielding `how` each branch's value, of type
    /// `result`: the `if`'s own, or for a leaf reached by address, the
    /// type of the value it is a leaf of (a branch of `none`s alone has
    /// no optional type of its own).
    fn emitIfYieldAs(self: *Emitter, sexp: Sexp, how: Yield, result: ?TypeId) Error!void {
        const cond = ir.If.cond(sexp);
        const else_ = ir.If.@"else"(sexp);
        if (else_ == .nil) return self.unsupported(sexp, "an `if` without `else` in value position");
        if (try self.hasAsMatch(cond)) {
            // A labeled block: the parts break out with the then-value;
            // falling through, the `else` value (`emitChain`).
            const label = try self.fmt("__rig_if_{d}", .{self.nextId()});
            try self.w.print("{s}: ", .{label});
            try self.openBrace();
            try self.pushScope();
            const End = struct {
                sexp: Sexp,
                label: []const u8,
                result: ?TypeId,
                how: Yield,
                fn run(c: *const @This(), e: *Emitter) Error!void {
                    try e.writeIndent(e.indent);
                    try e.w.print("break :{s} ", .{c.label});
                    try e.emitYieldBlock(ir.If.then(c.sexp), .{}, c.result, c.how);
                    try e.w.writeAll(";\n");
                }
            };
            const end: End = .{ .sexp = sexp, .label = label, .result = result, .how = how };
            try self.emitChain(try self.conditionParts(cond), 0, &end, null);
            try self.popScope();
            try self.writeIndent(self.indent);
            try self.w.print("break :{s} ", .{label});
            try self.emitYieldBlock(else_, .{}, result, how);
            try self.w.writeAll(";\n");
            return self.closeBrace();
        }
        if (rig.isConditionJoin(cond)) {
            // A labeled block: the nested `if`s of the parts break out
            // with the then-value; falling through, the `else` value.
            const parts = try self.conditionParts(cond);
            const label = try self.fmt("__rig_if_{d}", .{self.nextId()});
            try self.w.print("{s}: ", .{label});
            try self.openBrace();
            try self.writeIndent(self.indent);
            try self.pushScope();
            try self.openParts(parts);
            try self.writeIndent(self.indent);
            try self.w.print("break :{s} ", .{label});
            try self.emitYieldBlock(ir.If.then(sexp), .{}, result, how);
            try self.w.writeAll(";\n");
            try self.closeParts(parts.len, null);
            try self.popScope();
            try self.w.writeAll("\n");
            try self.writeIndent(self.indent);
            try self.w.print("break :{s} ", .{label});
            try self.emitYieldBlock(else_, .{}, result, how);
            try self.w.writeAll(";\n");
            return self.closeBrace();
        }
        try self.w.writeAll("if ");
        try self.pushScope();
        const prelude = try self.emitCond(cond);
        try self.emitYieldBlock(ir.If.then(sexp), prelude, result, how);
        try self.popScope();
        try self.w.writeAll(" else ");
        try self.emitYieldBlock(else_, .{}, result, how);
    }

    /// A block that yields its last expression: inline when it is a
    /// single expression, otherwise a labeled block. The value leaves the
    /// block, so a resource binding in tail position is moved out. A block
    /// ending in `return`/`break`/`continue` yields nothing and needs no
    /// label. `result` is the type the block yields.
    fn emitValueBlock(self: *Emitter, body: Sexp, prelude: Prelude, result: ?TypeId) Error!void {
        return self.emitYieldBlock(body, prelude, result, .value);
    }

    /// A block that yields its last expression `how`: the value, or the
    /// address of the leaf it is (`emitLeafPtr`).
    fn emitYieldBlock(self: *Emitter, body: Sexp, prelude: Prelude, result: ?TypeId, how: Yield) Error!void {
        const stmts = try self.stmtsOf(body);
        if (stmts.len == 0) return self.unsupported(body, "an empty block in value position");
        const last = stmts[stmts.len - 1];
        const ran = self.raw_yield;
        self.raw_yield = "";
        if (ran.len == 0 and stmts.len == 1 and prelude.isEmpty() and self.yieldsValue(last) and self.lowered.?.tempsOf(last).len == 0 and !try self.hasErasedCopies(last)) return self.emitYield(last, result, how);

        const terminates = isTerminatingStmt(last);
        // A block whose value is Void may end in a statement that gives
        // none, as a `catch` handler after a call that gives nothing
        // does: it breaks out with `{}`.
        if (!terminates and !self.yieldsValue(last) and result == self.facts.types.void_id and how == .value) {
            const label = try self.fmt("__rig_blk_{d}", .{self.nextId()});
            try self.w.print("{s}: ", .{label});
            try self.openBrace();
            try self.emitPrelude(prelude);
            try self.emitStmts(stmts);
            try self.writeIndent(self.indent);
            if (ran.len > 0) try self.w.print("{s} = .ran; ", .{ran});
            try self.w.print("break :{s} {{}};\n", .{label});
            return self.closeBrace();
        }
        if (!terminates and !self.yieldsValue(last)) return self.unsupported(last, "a block without a value in value position");
        var label: []const u8 = "";
        if (!terminates) {
            label = try self.fmt("__rig_blk_{d}", .{self.nextId()});
            try self.w.print("{s}: ", .{label});
        }
        try self.openBrace();
        try self.emitPrelude(prelude);
        try self.emitStmts(stmts[0 .. stmts.len - 1]);
        try self.writeIndent(self.indent);
        if (terminates) {
            try self.emitStmt(last);
        } else {
            const first = self.temp_slots.items.len;
            defer self.temp_slots.shrinkRetainingCapacity(first);
            const erased = self.erased_slots.items.len;
            defer self.erased_slots.shrinkRetainingCapacity(erased);
            try self.emitErasedSlots(last);
            try self.emitTempSlots(last);
            if (ran.len > 0) try self.w.print("{s} = .ran; ", .{ran});
            try self.w.print("break :{s} ", .{label});
            self.bare = true;
            try self.emitYield(last, result, how);
            try self.w.writeAll(";");
        }
        try self.w.writeAll("\n");
        try self.closeBrace();
    }

    /// `e`, a branch's value, yielded `how`.
    fn emitYield(self: *Emitter, e: Sexp, result: ?TypeId, how: Yield) Error!void {
        switch (how) {
            .value => return self.emitValueAs(e, result),
            .leaf_ptr => {
                self.bare = false;
                return self.emitLeafPtr(e, result orelse return self.unsupported(e, "an untyped branch"));
            },
        }
    }

    // -------------------------------------------------------------------------
    // Calls
    // -------------------------------------------------------------------------

    /// `rig.swapPlaces(&a, &b)` / `rig.swapValue(&place, value)`: each
    /// place by its address, a held write view as the pointer it is
    /// (`SemContext.swapCallOf`).
    fn emitSwapCall(self: *Emitter, args: []const Sexp, swap: facts.SwapCall) Error!void {
        const two = args.len == 2 and swap == .places;
        try self.w.writeAll(if (two) rt(.swapPlaces) ++ "(" else rt(.swapValue) ++ "(");
        // A place a swap writes is reached to write, whatever reads the
        // swap's result: its own `!` decides, as `emitViewAddress`'s does.
        const saved_read = self.read_place;
        defer self.read_place = saved_read;
        self.read_place = false;
        for (args, 0..) |a, i| {
            if (i > 0) try self.w.writeAll(", ");
            if (i == 0 or two) {
                if (!try self.emitHeldAddress(a)) try self.emitAddressOf(viewedPlace(a));
            } else try self.emitStored(a);
        }
        try self.w.writeAll(")");
    }

    /// How a value of type `ty` (viewed or not) reaches the String it
    /// views: directly, or through a `^String`; null for anything else.
    fn stringReach(self: *Emitter, ty: TypeId) ?[]const u8 {
        var t = self.peelViews(ty);
        var reach: []const u8 = "";
        while (t != self.facts.types.string_id) {
            const boxed = self.facts.types.get(t) != .shared;
            var held_view = false;
            t = switch (self.facts.types.get(t)) {
                .shared => |inner| self.peelViews(inner),
                else => blk: {
                    const inner = self.facts.layout(.boxedType, t) orelse return null;
                    held_view = self.isPtrViewTy(inner);
                    break :blk self.peelViews(inner);
                },
            };
            // A box's value is behind a pointer; a view it holds, or a
            // handle it holds, is one more, which Zig does not follow by
            // itself.
            const deref = boxed and (held_view or self.facts.types.get(t) == .shared);
            reach = self.fmt("{s}.value{s}", .{ reach, if (deref) ".*" else "" }) catch return null;
        }
        return reach;
    }

    /// `String(a, b)` → `rig.String.of(.{ a, &b })`; `!t.append(a, b)` →
    /// `t.add(.{ a, &b })`, the arguments written as `print`'s are
    /// (`emitPrintArgs`), so a place is read at the call; `!t.clear()` →
    /// `t.clear()`; `!t.reserve(n)` → `t.reserve(n)`; `!t.push[T, e](v)` →
    /// `t.pushInt(T, v, e)`; `!t.push(v, keep: k)` and `!t.push[T, e](v,
    /// keep: k)` → `t.pushKeep(T, v, k, e)`.
    fn emitStringCall(self: *Emitter, call: Sexp, op: facts.StringCall) Error!void {
        const args = ir.Call.args(call);
        switch (op) {
            .new => try self.w.writeAll(rt(.String) ++ ".of("),
            // `out.value(x)`, which the runtime writes as `print` writes a
            // part of another value (`rig.Printer.value`).
            .printer_value, .hasher_add => {
                const recv = ir.Member.object(self.facts.node(.calleeOf, call));
                try self.emitMemberBase(recv, self.typeOf(recv));
                try self.w.writeAll(if (op == .hasher_add) ".add(" else ".value(");
                try self.emitExpr(args[0]);
                return self.w.writeAll(")");
            },
            .append, .push, .push_int, .push_keep, .reserve, .truncate, .clear => {
                const recv = ir.Member.object(self.facts.node(.calleeOf, call));
                // `rig.rawCut(&t, &from, t.truncate(n))` where a `raw` block's
                // check reads `t`: from its new end at most.
                const cut = if ((op == .truncate or op == .clear) and recv.isKind(.write)) self.rawPlaceOf(self.rawLeft(), ir.Write.operand(recv)) else null;
                if (cut) |p| {
                    try self.w.writeAll(rt(.rawCut) ++ "(");
                    try self.emitAddressOf(p.node);
                    try self.w.print(", &{s}, ", .{p.from});
                }
                try self.emitMemberBase(recv, self.typeOf(recv));
                if (self.typeOf(recv)) |t| try self.writeReach(t);
                if (op == .clear) return self.w.writeAll(if (cut != null) ".clear())" else ".clear()");
                if (op == .push or op == .reserve or op == .truncate) {
                    try self.w.print(".{s}(", .{@tagName(op)});
                    try self.emitBare(args[0]);
                    return self.w.writeAll(if (cut != null) "))" else ")");
                }
                // `.pushInt(T, v, endian)`; a one-byte `T` takes `.little`.
                if (op == .push_int) {
                    try self.w.writeAll(".pushInt(");
                    try self.emitTypeTy(self.facts.node(.stringNumOf, self.facts.node(.calleeOf, call)) orelse return self.unsupported(call, "a `push` without its type"));
                    try self.w.writeAll(", ");
                    try self.emitBare(args[0]);
                    try self.w.writeAll(", ");
                    const given = self.facts.node(.ctArgsOf, call);
                    if (given.len == 2) try self.emitBare(given[1]) else try self.w.writeAll(rt(.Endian) ++ ".little");
                    return self.w.writeAll(")");
                }
                // `.pushKeep(T, v, k, endian)`: all of `v` is stored, the
                // first `k` bytes kept. A vector takes no byte order.
                if (op == .push_keep) {
                    const num = self.facts.node(.stringNumOf, self.facts.node(.calleeOf, call)) orelse return self.unsupported(call, "a `push` without its type");
                    try self.w.writeAll(".pushKeep(");
                    try self.emitTypeTy(num);
                    try self.w.writeAll(", ");
                    try self.emitBare(args[0]);
                    try self.w.writeAll(", ");
                    try self.emitBare(ir.Kwarg.value(args[1]));
                    try self.w.writeAll(", ");
                    const given = self.facts.node(.ctArgsOf, call);
                    if (given.len == 2) try self.emitBare(given[1]) else try self.w.writeAll(rt(.Endian) ++ ".little");
                    return self.w.writeAll(")");
                }
                try self.w.writeAll(".add(");
            },
        }
        try self.emitPrintArgs(args, .{});
        try self.w.writeAll(")");
    }

    /// A built-in element method: `!dst.copy(src)` is `rig.copy(dst,
    /// src)`, `fill` and `swap` likewise, and `read` and `write` are
    /// `rig.readInt` and `rig.writeInt`, on self's elements
    /// (`emitElems`). The arguments are plain data, so none is hoisted.
    fn emitElemCall(self: *Emitter, call: Sexp, ec: facts.ElemCall) Error!void {
        const callee = self.facts.node(.calleeOf, call);
        const args = ir.Call.args(call);
        switch (ec.op) {
            // `rig.readInt(T, bytes, at, endian)`,
            // `rig.writeInt(T, bytes, at, value, endian)`, and for a vector
            // `rig.simdRead` and `rig.simdWrite`, whose one-byte lanes need
            // no byte order.
            .read, .write => {
                const vector = self.facts.types.get(ec.num) == .simd;
                // A test known to pass is omitted (`provenOf`).
                const proven = provenTests(self.provenOf(callee));
                const read = ec.op == .read;
                try self.w.writeAll(if (vector) (if (proven != null)
                    (if (read) rt(.simdReadProven) ++ "(" else rt(.simdWriteProven) ++ "(")
                else if (read) rt(.simdRead) ++ "(" else rt(.simdWrite) ++ "(") else if (proven != null)
                    (if (read) rt(.readIntProven) ++ "(" else rt(.writeIntProven) ++ "(")
                else if (read) rt(.readInt) ++ "(" else rt(.writeInt) ++ "(");
                try self.emitTypeTy(ec.num);
                try self.w.writeAll(", ");
                try self.emitElems(ir.Member.object(callee));
                for (args) |a| {
                    try self.w.writeAll(", ");
                    try self.emitBare(a);
                }
                try self.w.writeAll(", ");
                const given = self.facts.node(.ctArgsOf, call);
                if (given.len == 2) try self.emitBare(given[1]) else try self.w.writeAll(rt(.Endian) ++ ".little");
                if (proven) |p| try self.w.print(", .{s}", .{p});
            },
            // `xs.pushBytes(T, value, endian)`.
            .push_bytes => {
                const recv = ir.Member.object(callee);
                try self.emitMemberBase(recv, self.typeOf(recv));
                try self.w.writeAll(".pushBytes(");
                try self.emitTypeTy(ec.num);
                try self.w.writeAll(", ");
                try self.emitBare(args[0]);
                try self.w.writeAll(", ");
                const given = self.facts.node(.ctArgsOf, call);
                if (given.len == 2) try self.emitBare(given[1]) else try self.w.writeAll(rt(.Endian) ++ ".little");
            },
            // `rig.rt(@as(V, @splat(x)))`.
            .splat => {
                try self.writeVectorOpen(ec.num);
                try self.w.writeAll("@splat(");
                try self.emitBare(args[0]);
                return self.w.writeAll(")))");
            },
            // `rig.maskTrueLanes(Lanes, m)`: the prelude's iterator, holding
            // the bits of `m` in the form the runtime picks for the target.
            .lanes => {
                try self.w.writeAll(rt(.maskTrueLanes) ++ "(");
                try self.emitTypeTy(ec.elem);
                try self.w.writeAll(", ");
                try self.emitBare(ir.Member.object(callee));
                return self.w.writeAll(")");
            },
            // `rig.maskBits(m)`, `rig.maskFirst(m)`, `rig.maskAny(m)`,
            // `rig.maskAll(m)`: the runtime lowers each per target.
            .bits, .first, .any, .all => {
                const obj = ir.Member.object(callee);
                // `@as(u64, @bitCast(@as(f64, x)))`: a float's bits.
                if (ec.op == .bits and self.facts.types.get(ec.num) == .float) {
                    try self.writeAsOpen(ec.elem);
                    try self.w.writeAll("@bitCast(");
                    try self.writeAsOpen(ec.num);
                    try self.emitBare(obj);
                    return self.w.writeAll(")))");
                }
                // `m.bit_not().bits()` is `rig.maskBitsNot(m)`: NEON flips
                // the bits after the reduction, where flipping the lanes
                // first costs a vector instruction per 16 lanes.
                if (ec.op == .bits and obj.isKind(.call)) if (self.facts.node(.elemCallOf, self.facts.node(.calleeOf, obj))) |inner| if (inner.op == .bit_not) {
                    try self.w.writeAll(rt(.maskBitsNot) ++ "(");
                    try self.emitBare(ir.Member.object(self.facts.node(.calleeOf, obj)));
                    return self.w.writeAll(")");
                };
                try self.w.writeAll(switch (ec.op) {
                    .bits => rt(.maskBits) ++ "(",
                    .first => rt(.maskFirst) ++ "(",
                    .any => rt(.maskAny) ++ "(",
                    else => rt(.maskAll) ++ "(",
                });
                try self.emitBare(ir.Member.object(callee));
                return self.w.writeAll(")");
            },
            // `rig.maskSelect(m, a, b)`.
            .select => {
                try self.w.writeAll(rt(.maskSelect) ++ "(");
                try self.emitBare(ir.Member.object(callee));
                for (args) |a| {
                    try self.w.writeAll(", ");
                    try self.emitBare(a);
                }
                return self.w.writeAll(")");
            },
            // `@as([n]T, v)`, or `rig.maskArray(m)`.
            .array => {
                if (ec.elem == self.facts.types.bool_id) {
                    try self.w.writeAll(rt(.maskArray) ++ "(");
                    try self.emitBare(ir.Member.object(callee));
                    return self.w.writeAll(")");
                }
                try self.w.writeAll("@as([");
                try self.emitTypeTy(self.facts.types.get(ec.num).simd.len);
                try self.w.writeAll("]");
                try self.emitTypeTy(ec.elem);
                try self.w.writeAll(", ");
                try self.emitBare(ir.Member.object(callee));
                return self.w.writeAll(")");
            },
            // `rig.lookup(t, idx)`, lowered per target by the runtime.
            .lookup => {
                try self.w.writeAll(rt(.lookup) ++ "(");
                try self.emitBare(ir.Member.object(callee));
                try self.w.writeAll(", ");
                try self.emitBare(args[0]);
                return self.w.writeAll(")");
            },
            // `rig.lag(k, cur, prev)`: one constant shuffle.
            .lag => {
                try self.w.writeAll(rt(.lag) ++ "(");
                try self.emitBare(self.facts.node(.ctArgsOf, call)[0]);
                try self.w.writeAll(", ");
                try self.emitBare(ir.Member.object(callee));
                try self.w.writeAll(", ");
                try self.emitBare(args[0]);
                return self.w.writeAll(")");
            },
            // `rig.withLane(v, i, x)`.
            .with => {
                try self.w.writeAll(rt(.withLane) ++ "(");
                try self.emitBare(ir.Member.object(callee));
                for (args) |a| {
                    try self.w.writeAll(", ");
                    try self.emitBare(a);
                }
                return self.w.writeAll(")");
            },
            // `(~x)`, or a mask's lanes flipped.
            .bit_not => {
                const obj = ir.Member.object(callee);
                const lanes = switch (self.facts.types.get(self.peelViews(ec.num))) {
                    .simd => |v| v.elem,
                    else => self.peelViews(ec.num),
                };
                if (lanes == self.facts.types.bool_id and lanes != self.peelViews(ec.num)) {
                    try self.w.writeAll(rt(.maskNot) ++ "(");
                    try self.emitBare(obj);
                    return self.w.writeAll(")");
                }
                // In self's type, so that a literal is typed.
                try self.w.writeAll("(~");
                try self.writeAsOpen(ec.num);
                try self.emitBare(obj);
                return self.w.writeAll("))");
            },
            // `@as(Int, @clz(x))`: the builtin counts in self's
            // type, a bit pattern for a signed one, and gives a smaller
            // unsigned integer, which widens to `Int`.
            .leading_zeros, .trailing_zeros, .count_ones => {
                try self.writeAsOpen(ec.elem);
                try self.w.writeAll(switch (ec.op) {
                    .leading_zeros => "@clz(",
                    .trailing_zeros => "@ctz(",
                    else => "@popCount(",
                });
                try self.writeAsOpen(ec.num);
                try self.emitBare(ir.Member.object(callee));
                return self.w.writeAll(")))");
            },
            // `rig.abs(@as(T, x))`; a float's `@floor(@as(f64, x))`, and
            // `@ceil` and `@trunc`.
            .abs, .floor, .ceil, .trunc => {
                try self.w.writeAll(switch (ec.op) {
                    .abs => rt(.abs) ++ "(",
                    .floor => "@floor(",
                    .ceil => "@ceil(",
                    else => "@trunc(",
                });
                try self.writeAsOpen(ec.num);
                try self.emitBare(ir.Member.object(callee));
                return self.w.writeAll("))");
            },
            // `rig.powInt(@as(T, n), @as(K, k))`.
            .pow => {
                try self.w.writeAll(rt(.powInt) ++ "(");
                try self.writeAsOpen(ec.num);
                try self.emitBare(ir.Member.object(callee));
                try self.w.writeAll("), ");
                try self.writeAsOpen(ec.elem);
                try self.emitBare(args[0]);
                return self.w.writeAll("))");
            },
            // `@as(f64, @bitCast(@as(u64, u)))`.
            .from_bits => {
                try self.writeAsOpen(ec.num);
                try self.w.writeAll("@bitCast(");
                try self.writeAsOpen(ec.elem);
                try self.emitBare(args[0]);
                return self.w.writeAll(")))");
            },
            // `std.math.nan(f64)`, `std.math.inf(f64)`.
            .nan, .inf => {
                try self.w.print("std.math.{s}(", .{@tagName(ec.op)});
                try self.emitTypeTy(ec.num);
                return self.w.writeAll(")");
            },
            // `rig.frexpFraction(x)`, `rig.frexpExponent(x)`.
            .fraction, .exponent => {
                try self.w.writeAll(if (ec.op == .fraction) rt(.frexpFraction) ++ "(" else rt(.frexpExponent) ++ "(");
                try self.emitBare(ir.Member.object(callee));
                return self.w.writeAll(")");
            },
            // The low bits, read in the target's signedness.
            .wrap => return self.emitWrap(args[0], ec),
            // `rig.enumFromText(E, E.__rig_text, word)`: `word` found in
            // the table of `E`'s names (`emitTextTable`).
            .from_text => {
                // `__rig_sym.fromText(word)`: a symbol the program writes.
                if (ec.num == self.facts.types.symbol_id) {
                    self.uses_symbols = true;
                    try self.w.writeAll("__rig_sym.fromText(");
                    try self.emitArgs(call);
                    return self.w.writeAll(")");
                }
                try self.w.writeAll(rt(.enumFromText) ++ "(");
                try self.emitTypeTy(ec.num);
                try self.w.writeAll(", ");
                try self.writeTextTable(ec.num);
                try self.w.writeAll(", ");
                try self.emitArgs(call);
                return self.w.writeAll(")");
            },
            // `rig.slotOf(n, i)`: `Slot[n].of(i)`.
            .from_int => if (self.facts.types.get(ec.num) == .slot) {
                try self.w.writeAll(rt(.slotOf) ++ "(");
                try self.emitTypeTy(self.facts.types.get(ec.num).slot);
                try self.w.writeAll(", ");
                try self.emitBare(args[0]);
                return self.w.writeAll(")");
            } else {
                try self.w.writeAll(rt(.enumFromInt) ++ "(");
                try self.emitTypeTy(ec.num);
                try self.w.writeAll(", ");
                try self.writeAsOpen(ec.elem);
                try self.emitBare(args[0]);
                return self.w.writeAll("))");
            },
            // `rig.sum(elems, start)`, `0` when none is given.
            .sum => {
                try self.w.writeAll(rt(.sum) ++ "(");
                try self.emitElems(ir.Member.object(callee));
                try self.w.writeAll(", ");
                if (args.len == 1) try self.emitBare(ir.get(args[0], .value)) else try self.w.writeAll("0");
                return self.w.writeAll(")");
            },
            // `rig.prefetch(elems, i)`: element `i` asked for.
            .prefetch => {
                try self.w.writeAll(rt(.prefetch) ++ "(");
                try self.emitElems(ir.Member.object(callee));
                try self.w.writeAll(", ");
                try self.emitBare(args[0]);
                return self.w.writeAll(")");
            },
            // `rig.orderOf(a, b)`: an `Order` (`Checker.orderCall`). A
            // projected self is its place, as the bare self is; the
            // argument is written as rule off writes it (a String's
            // `.bytes()`), so the projection changes neither.
            .order => {
                try self.w.writeAll(rt(.orderOf) ++ "(");
                try self.emitExpr(self.seeProjected(ir.Member.object(callee)));
                try self.w.writeAll(", ");
                try self.emitExpr(if (args[0].isKind(.kwarg)) ir.Kwarg.value(args[0]) else args[0]);
                return self.w.writeAll(")");
            },
            // `rig.totalOrder(a, b)`: an `Order` (`Checker.floatCall`).
            .total_order => {
                try self.w.writeAll(rt(.totalOrder) ++ "(");
                try self.emitExpr(ir.Member.object(callee));
                try self.w.writeAll(", ");
                try self.emitExpr(if (args[0].isKind(.kwarg)) ir.Kwarg.value(args[0]) else args[0]);
                return self.w.writeAll(")");
            },
            // `rig.hash(x)`, of the value self reaches.
            .hash => {
                try self.w.writeAll(rt(.hash) ++ "(");
                try self.emitExpr(self.seeProjected(ir.Member.object(callee)));
                return self.w.writeAll(")");
            },
            .swap_bytes => {
                try self.w.writeAll("@byteSwap(");
                try self.writeAsOpen(ec.num);
                try self.emitBare(ir.Member.object(callee));
                return self.w.writeAll("))");
            },
            .copy_from, .fill, .swap => {
                // A swap's tests known to pass, of both indexes, are
                // omitted (`provenOf`).
                const proven = if (ec.op == .swap) provenTests(self.provenOf(callee)) else null;
                try self.w.writeAll(switch (ec.op) {
                    .copy_from => rt(.copy) ++ "(",
                    .fill => rt(.fill) ++ "(",
                    else => if (proven != null) rt(.swapProven) ++ "(" else rt(.swap) ++ "(",
                });
                try self.emitElems(ir.Member.object(callee));
                for (args) |a| {
                    try self.w.writeAll(", ");
                    if (self.facts.node(.viewsTempArray, a)) {
                        try self.zigTemporary(a);
                        try self.w.writeAll("&");
                    }
                    try self.emitBare(a);
                }
                if (proven) |p| try self.w.print(", .{s}", .{p});
            },
        }
        try self.w.writeAll(")");
    }

    /// `I32.wrap(x)`: to a narrower target, truncate the source's bits;
    /// to a wider one, widen at the source's signedness; then read the
    /// bits as the target.
    fn emitWrap(self: *Emitter, arg: Sexp, ec: facts.ElemCall) Error!void {
        const from = self.facts.types.get(ec.elem).int;
        const to = self.facts.types.get(ec.num).int;
        const wf = from.width();
        const wt = to.width();
        try self.writeAsOpen(ec.num);
        try self.w.writeAll("@bitCast(");
        if (wt < wf) {
            try self.w.print("@as(u{d}, @truncate(@as(u{d}, @bitCast(", .{ wt, wf });
            try self.writeAsOpen(ec.elem);
            try self.emitBare(arg);
            return self.w.writeAll(")))))))");
        }
        if (wt == wf) {
            try self.writeAsOpen(ec.elem);
            try self.emitBare(arg);
            return self.w.writeAll(")))");
        }
        try self.w.print("@as({c}{d}, @intCast(", .{ @as(u8, if (from.signed) 'i' else 'u'), wt });
        try self.writeAsOpen(ec.elem);
        try self.emitBare(arg);
        try self.w.writeAll(")))))");
    }

    /// `rig.rt(@as(V, `, which a vector's construction closes with `))`
    /// after its value.
    /// Every vector a program makes comes from a construction (`splat`,
    /// `Simd[T, n](a)`, a scalar splatted beside a vector), a parameter,
    /// or bytes read when the program runs, and a module constant that
    /// holds one is a Zig `var` (`emitConst`); so
    /// with each construction a run-time value, no vector is known to Zig
    /// when it compiles, and a lane that overflows panics when the program
    /// runs, as Rig specifies, rather than stopping Zig's fold.
    fn writeVectorOpen(self: *Emitter, vt: TypeId) Error!void {
        try self.w.writeAll(if (self.isMask(vt)) rt(.rt) ++ "(" ++ rt(.maskOf) ++ "(" else rt(.rt) ++ "(@as(");
        try self.emitTypeTy(vt);
        try self.w.writeAll(", ");
    }

    /// The elements of a method's self (a slice, an array, a List, or
    /// a `?String`, viewed or not) as a Zig slice or array pointer: a
    /// slice or `?String` as it is, an array through its address (writable
    /// when self is written `!xs`), a List through its items.
    fn emitElems(self: *Emitter, recv: Sexp) Error!void {
        const writes = recv.isKind(.write);
        const place = if (recv.isKind(.write) or recv.isKind(.read)) ir.get(recv, .operand) else recv;
        const ty = self.peelViews(self.typeOf(place) orelse return self.unsupported(recv, "an untyped `self`"));
        if (self.isListTy(ty)) {
            try self.emitExpr(place);
            return self.w.writeAll(".items()");
        }
        if (self.facts.types.get(ty) == .array) {
            const saved_read = self.read_place;
            defer self.read_place = saved_read;
            self.read_place = !writes;
            return self.emitAddressOf(place);
        }
        // A String viewed to read, `(?s).read[...]`, views its bytes.
        if (self.stringReach(ty)) |reach| {
            try self.emitBaseExpr(place);
            return self.w.print("{s}.bytes()", .{reach});
        }
        try self.emitBare(place);
    }

    /// A call, inside what its record opens around it, outermost first
    /// (`lir.Call.Wrap`). A std maker's call checked as Rig compiles
    /// (`const_maker`) has its callee's `T!` unwrapped, a failure the
    /// checker ruled out reported as a bug in Rig (`rig.makerPanic`),
    /// never Zig's `unreachable`. The callee takes a slot for a failure's
    /// fields, which the call is given in a block of its own, as a
    /// `catch` gives one (`openCatchSlot`).
    fn emitCall(self: *Emitter, sexp: Sexp) Error!void {
        const c = try self.callRecord(sexp);
        if (!c.wrap.const_maker) return self.emitCallHeld(sexp, c);
        // A maker that declares a set without fields takes no slot.
        const id = self.nextId();
        if (!self.failsWithFieldsCall(sexp)) {
            try self.w.writeAll("(");
            try self.emitCallHeld(sexp, c);
            return self.w.print(" catch |__rig_maker_{d}| " ++ rt(.makerPanic) ++ "(__rig_maker_{d}))", .{ id, id });
        }
        const name = try self.fmt("__rig_fail_{d}", .{id});
        const label = try self.fmt("__rig_fb_{d}", .{id});
        const saved = self.fail_slot;
        defer self.fail_slot = saved;
        try self.w.print("({s}: {{ var {s}: " ++ rt(.ErrData) ++ " = undefined; break :{s} ", .{ label, name, label });
        self.fail_slot = .{ .call = sexp, .expr = try self.fmt(rt(.failSlot) ++ "(&{s})", .{name}) };
        try self.emitCallHeld(sexp, c);
        try self.w.print(" catch |{s}_e| " ++ rt(.makerPanic) ++ "({s}_e); }})", .{ name, name });
    }

    /// A call whose parts are held first (`held`): every argument that is
    /// not pure goes into a typed temporary, in source order, after self
    /// (see `hoistSelf`), and the call itself runs last. An owned
    /// temporary, including a self the method consumes, is dropped if a
    /// later argument leaves, and handed to the callee (its flag cleared)
    /// only when the call runs. `pair(mk(1)!, mk(2)!)`, with `mk`
    /// returning a `List[Int]`:
    ///
    ///     __rig_call_N: {
    ///         var __rig_arg_N_0: rig.List(i64) = try mk(1);
    ///         var __rig_live_N_0 = true;
    ///         defer if (__rig_live_N_0) rig.drop(&__rig_arg_N_0);
    ///         var __rig_arg_N_1: rig.List(i64) = try mk(2);
    ///         ...
    ///         break :__rig_call_N pair(rig.take(&__rig_live_N_0, __rig_arg_N_0), ...);
    ///     }
    fn emitCallHeld(self: *Emitter, sexp: Sexp, c: *const facts.lir.Call) Error!void {
        switch (c.kind) {
            .elem => return self.emitElemCall(sexp, self.facts.node(.elemCallOf, self.facts.node(.calleeOf, sexp)).?),
            // `Simd[T, n](a)`: the vector of an array's elements.
            .simd_conversion => {
                try self.writeVectorOpen(self.typeOf(sexp).?);
                try self.emitBare(ir.Call.args(sexp)[0]);
                return self.w.writeAll("))");
            },
            else => {},
        }
        if (!c.wrap.held) return self.emitCallDirect(sexp, c);
        const id = self.nextId();
        try self.w.print("__rig_call_{d}: ", .{id});
        try self.openBrace();
        const first = self.hoisted.items.len;
        {
            // A duration form that joins the call's failure, held first,
            // leaves the call's block with the callee's error.
            const saved = self.fold_label;
            defer self.fold_label = saved;
            self.fold_label = if (c.wrap.folds) try self.fmt("__rig_call_{d}", .{id}) else null;
            try self.hoistParts(sexp, id);
        }
        try self.writeIndent(self.indent);
        try self.w.print("break :__rig_call_{d} ", .{id});
        try self.emitCallDirect(sexp, c);
        self.hoisted.shrinkRetainingCapacity(first);
        try self.w.writeAll(";\n");
        try self.closeBrace();
    }

    /// A call. One that may reach an inlined function (`rt_plain`,
    /// `rt_optional`, `rt_fallible`) is read through
    /// `rig.rt`: Zig analyzes that body at the call, where a result that
    /// does not depend on the arguments is known at compile time, as is a
    /// `const` bound to it, so arithmetic on it would be folded where Rig
    /// specifies a check when the program runs. `rig.rt` keeps the
    /// whole result, error or optional included, a run-time value.
    ///
    /// An optional or fallible result is made a run-time value by a `var`
    /// in place, not by `rig.rt`. A fallible result is a `const` first,
    /// which the `var` copies: Zig takes a failure a call stores into a
    /// `var` as handled and drops its sites from the error return trace,
    /// which a failure's trace shows (`rig.writeTrace`). Not `rig.rt`: Zig passes such a value to a function
    /// through memory, and where it is a choice between a copy written
    /// field by field (payload, then flag) and Zig's constant `null`,
    /// LLVM keeps that round trip, whose whole-word load cannot be
    /// forwarded from the two stores and waits for both to reach the
    /// cache. An inline `rig.rt` would do the same, at four times the
    /// compile time of a large program (records: perf-stage/table-reads.md).
    fn emitCallDirect(self: *Emitter, sexp: Sexp, c: *const facts.lir.Call) Error!void {
        if (c.kind == .task or c.kind == .actor_spawn) return self.emitTask(sexp, c.kind);
        if (c.wrap.rt_optional or c.wrap.rt_fallible) {
            const id = self.nextId();
            try self.w.print("(__rig_rt_{d}: {{ {s} __rig_{s}_{d} = ", .{ id, if (c.wrap.rt_optional) "var" else "const", if (c.wrap.rt_optional) "v" else "c", id });
            try self.emitCallPlain(sexp, c);
            if (c.wrap.rt_fallible) try self.w.print("; var __rig_v_{d} = __rig_c_{d}", .{ id, id });
            return self.w.print("; _ = &__rig_v_{d}; break :__rig_rt_{d} __rig_v_{d}; }})", .{ id, id, id });
        }
        if (c.wrap.rt_plain) try self.w.writeAll(rt(.rt) ++ "(");
        try self.emitCallPlain(sexp, c);
        if (c.wrap.rt_plain) try self.w.writeAll(")");
    }

    /// `f(x)&`: the call started as a task, its arguments evaluated here
    /// (`rig.Task(T).spawn`). A fork's record is made in its slot
    /// (`rig.Task(T).frame.spawn`, `task_record`), and started there by
    /// its binding (`emitSet`). A method's self goes by its address,
    /// which the runtime passes on, or reads when the method takes its
    /// self by value (`spawnMethod`).
    fn emitTask(self: *Emitter, sexp: Sexp, kind: facts.lir.CallKind) Error!void {
        // A fork whose record its binding statement made in its slot.
        if (self.task_slot) |ts| if (sameNode(ts.call, sexp)) return self.w.print("{s}.start()", .{ts.name});
        const callee = self.facts.node(.calleeOf, sexp);
        // `c.m(x)&` through an actor's handle (`rig.actorSpawn`).
        if (kind == .actor_spawn) {
            const obj = ir.Member.object(callee);
            try self.w.writeAll(rt(.actorSpawn) ++ "(");
            try self.emitMemberBase(obj, self.typeOf(obj) orelse return self.unsupported(obj, "an untyped actor handle"));
            try self.w.print(", \"{s}\", .{{ ", .{self.srcText(ir.Member.name(callee))});
            try self.emitArgs(sexp);
            return self.w.print(" }}, {})", .{self.facts.callDepth(sexp) orelse 0});
        }
        try self.emitTypeTy(self.typeOf(sexp) orelse return self.unsupported(sexp, "an untyped task"));
        // A task that stays in its maker's frame, a fork, starts so.
        if (self.taskInFrame(sexp)) try self.w.writeAll(".frame");
        // Through a witness: its method, given self as it takes it.
        if (self.facts.node(.dispatchOf, sexp)) |d| if (d == .static and !d.static.self_arg and d.static.self_mode != .value) {
            const recv = self.facts.node(.selfOf, sexp) orelse return self.unsupported(sexp, "a call through a witness without its self");
            try self.w.writeAll(if (self.facts.node(.isLocalTask, sexp)) ".spawnWitnessLocal(" else ".spawnWitness(");
            try self.writeWitnessMethod(d.static);
            try self.w.writeAll(", ");
            try self.emitSelfAddress(recv, d.static);
            try self.w.writeAll(", .{ ");
            try self.emitArgs(sexp);
            return self.w.writeAll(" })");
        };
        // Through an API object whose braces let it go to the task: its
        // table's entry, given the address the object holds.
        if (self.facts.node(.dispatchOf, sexp)) |d| if (d == .dynamic) {
            const recv = if (d.dynamic.self_arg) ir.Call.args(sexp)[0] else self.facts.node(.selfOf, sexp) orelse return self.unsupported(sexp, "a call through an API object without its self");
            try self.w.writeAll(if (self.facts.node(.isLocalTask, sexp)) ".spawnObjectLocal(" else ".spawnObject(");
            try self.emitExpr(viewedPlace(recv));
            try self.w.print(", \"{s}\", .{{ ", .{d.dynamic.method});
            try self.emitArgs(sexp);
            return self.w.writeAll(" })");
        };
        if (self.facts.node(.dispatchOf, sexp)) |d| if (d == .static) {
            try self.w.writeAll(if (self.facts.node(.isLocalTask, sexp)) ".spawnLocal(" else ".spawn(");
            try self.writeWitnessMethod(d.static);
            try self.w.writeAll(", .{ ");
            if (!d.static.self_arg) try self.emitExpr(self.facts.node(.selfOf, sexp) orelse return self.unsupported(sexp, "a call through a witness without its self"));
            try self.emitArgsAfter(sexp, !d.static.self_arg);
            return self.w.writeAll(" })");
        };
        if (self.facts.node(.selfOf, sexp)) |recv| {
            const saved = self.read_place;
            defer self.read_place = saved;
            self.read_place = !self.facts.node(.selfWrites, sexp);
            const name = self.srcText(ir.Member.name(callee));
            const recv_ty = self.typeOf(recv);
            // A self the method takes by value goes to the task as a
            // value, moved or copied, as a plain call passes it: out of
            // each box for a consuming method, and never by the address
            // of a Zig temporary.
            if (recv_ty) |t| if (self.facts.layout(.methodSelfMode, .{ t, name }) == .value) {
                try self.w.writeAll(if (self.facts.node(.isLocalTask, sexp)) ".spawnMethodValueLocal(" else ".spawnMethodValue(");
                try self.emitReached(callee, name);
                try self.w.print(", \"{s}\", .{{ ", .{name});
                try self.emitArgs(sexp);
                return self.w.writeAll(" })");
            };
            try self.w.writeAll(if (self.facts.node(.isLocalTask, sexp)) ".spawnMethodLocal(" else ".spawnMethod(");
            // A self behind a shared handle or in a box is reached as a
            // plain call reaches it, and the method is given the value's
            // address there, never the handle's or the box's.
            const reached = if (recv_ty) |t| self.facts.layout(.unwrapAccess, t) != self.facts.layout(.unwrapViews, t) else false;
            if (reached) {
                try self.w.writeAll("&");
                try self.emitReached(callee, name);
            } else try self.emitAddressOf(viewedPlace(recv));
            try self.w.print(", \"{s}\", .{{ ", .{name});
        } else {
            try self.w.writeAll(if (self.facts.node(.isLocalTask, sexp)) ".spawnLocal(" else if (self.facts.isDenseCall(sexp)) ".spawnDense(" else ".spawn(");
            try self.emitExpr(callee);
            try self.w.writeAll(", .{ ");
        }
        try self.emitArgs(sexp);
        try self.w.writeAll(" })");
    }

    /// A call whose duration form joins its failure (`folds`) is a block
    /// the conversion's failure breaks out of, with the callee's error,
    /// as the call's own failure: `i.add(ms: t)!`.
    fn emitCallPlain(self: *Emitter, sexp: Sexp, c: *const facts.lir.Call) Error!void {
        const saved = self.fold_label;
        defer self.fold_label = saved;
        self.fold_label = if (c.wrap.folds) try self.fmt("__rig_fd_{d}", .{self.nextId()}) else null;
        if (self.fold_label) |label| try self.w.print("({s}: {{ break :{s} ", .{ label, label });
        try self.emitCallArgs(sexp, c.kind);
        if (c.wrap.folds) try self.w.writeAll("; })");
    }

    /// `emitCallPlain`, the call itself, by the form lowering recorded
    /// (`lir.CallKind`).
    fn emitCallArgs(self: *Emitter, sexp: Sexp, kind: facts.lir.CallKind) Error!void {
        const callee = self.facts.node(.calleeOf, sexp);
        const args = ir.Call.args(sexp);
        switch (kind) {
            .print => return self.emitPrint(args),
            .warn => return self.emitWarn(args),
            // A conversion, or one through an alias of the number type it
            // names.
            .conversion, .alias_conversion => return self.emitConversion(sexp),
            .swap => return self.emitSwapCall(args, self.facts.node(.builtinOf, sexp).?.swap),
            .extreme => return self.emitExtreme(sexp, self.facts.node(.builtinOf, sexp).?.extreme),
            .string => return self.emitStringCall(sexp, self.facts.node(.stringCall, sexp).?),
            .list, .alias_list => return self.emitListConstruction(sexp),
            .table => return self.emitTableConstruction(sexp),
            .signal => return self.emitSignalConstruction(sexp),
            .alias_signal => {
                try self.emitTypeTy(self.typeOf(sexp).?);
                return self.emitSignalConstruction(sexp);
            },
            // A value of the object an alias names.
            .alias_object => {
                const t = self.typeOf(sexp) orelse return self.unsupported(sexp, "an untyped call through an alias");
                if (self.facts.layout(.namedNoneOf, t) != null) return self.emitNamedNoneConstructor(sexp, null);
                try self.emitTypeTy(t);
                return self.emitFieldInit(args, self.declFields(t), self.declOf(t));
            },
            .variant => return self.emitVariantLit(sexp),
            .inline_invoke => return self.emitInlineInvoke(sexp),
            // A call through an API reaches its method through the witness,
            // or through an API object's table.
            .witness => return self.emitWitnessCall(sexp, self.facts.node(.dispatchOf, sexp).?.static),
            .object => return self.emitObjectCall(sexp, self.facts.node(.dispatchOf, sexp).?.dynamic),
            .stack_closure => {
                try self.w.print("{s}.__rig_invoke(", .{self.localOf(callee).?.zig_name});
                try self.emitArgs(sexp);
                return self.w.writeAll(")");
            },
            .constructor => return self.emitConstructor(sexp, if (callee.isKind(.dot_type)) self.facts.nominalDecl(self.typeOf(sexp).?).?.sym else self.facts.node(.symbolOf, callee).?),
            // A member callee without a type of its own names a variant
            // through its enum (`Shape.circle(r: 2)`, `m.Shape.circle(r: 2)`)
            // or a type in another module (`m.Type(field: v)`).
            .error_member => return self.emitErrorMember(sexp, self.typeOf(sexp).?, self.srcText(ir.Member.name(callee))),
            .variant_member => {
                const t = self.typeOf(sexp).?;
                try self.writeAsOpen(t);
                try self.emitVariantPayload(sexp, t, self.srcText(ir.Member.name(callee)));
                return self.w.writeAll(")");
            },
            .foreign_object => {
                if (self.facts.layout(.namedNoneOf, self.typeOf(sexp).?) != null) return self.emitNamedNoneConstructor(sexp, null);
                try self.emitMember(callee);
                return self.emitFieldInit(args, self.declFields(self.typeOf(sexp).?), self.declOf(self.typeOf(sexp).?));
            },
            // `m.Wrap[Int](v: 3)`, `m.Wrap(v: 3)`, `.(v: 3)` where an
            // `m.Wrap[Int]` goes: the instance sema gave it.
            .instance => {
                const t = self.typeOf(sexp).?;
                if (self.facts.layout(.namedNoneOf, t) != null) return self.emitNamedNoneConstructor(sexp, null);
                try self.emitTypeTy(t);
                return self.emitFieldInit(args, self.declFields(t), self.declOf(t));
            },
            // A callable view calls through its `rig.FnRef`.
            .fn_ref => {
                try self.emitExpr(callee);
                try self.w.writeAll(".call(.{ ");
                try self.emitArgs(sexp);
                return self.w.writeAll(" })");
            },
            // An owned closure handle, held by a name or a field, or a call
            // yielding a view of one, held by pointer.
            .closure_handle => {
                try self.emitExpr(callee);
                if (callee.isKind(.call) and self.isPtrViewTy(self.typeOf(callee).?)) try self.w.writeAll(".*");
                try self.w.writeAll(".value.invoke(.{ ");
                try self.emitArgs(sexp);
                return self.w.writeAll(" })");
            },
            .builtin_method => return self.emitBuiltinCall(sexp, callee, self.facts.node(.builtinCallOf, callee).?),
            // `task.all(a, b, ...)`: the tasks, waited for together, giving
            // their values or nothing, as the checker decided.
            .task_join => {
                const out = self.slotOf(sexp);
                try self.w.writeAll(rt(.waitTasksInto) ++ "(.{ ");
                try self.emitArgs(sexp);
                return self.w.print(" }}, {s}, {})", .{ out, self.facts.node(.taskJoinOf, sexp).? });
            },
            // `c.m(args)` through an actor's handle: a message the runtime
            // sends, which waits for the answer.
            .actor_call => {
                const obj = ir.Member.object(callee);
                try self.w.writeAll(rt(.actorCall) ++ "(");
                try self.emitMemberBase(obj, self.typeOf(obj) orelse return self.unsupported(obj, "an untyped actor handle"));
                try self.w.print(", \"{s}\", .{{ ", .{self.srcText(ir.Member.name(callee))});
                try self.emitArgs(sexp);
                // The method's proven depth, or 0 for none: the room an inline
                // run needs (`Actor.claim`).
                return self.w.print(" }}, {})", .{self.facts.callDepth(sexp) orelse 0});
            },
            // `task.select(name: arm, ...)`: the value of the select's own
            // type (`rig.Select`), the winner's variant.
            .select_value => {
                // The runtime's own call, which takes no slot.
                _ = self.takeFailSlot(sexp);
                try self.w.writeAll(rt(.selectValue) ++ "(");
                try self.emitTypeTy(self.facts.types.get(self.typeOf(sexp).?).fallible.ok);
                try self.w.writeAll(", .{ ");
                for (args, 0..) |arm, i| {
                    if (i > 0) try self.w.writeAll(", ");
                    try self.emitExpr(argValue(arm));
                }
                return self.w.writeAll(" })");
            },
            // `task.poll(name: arm, ...)`: the select's value, of the
            // winner's variant, or none when no arm can complete now.
            .poll_value => {
                try self.w.writeAll(rt(.pollValue) ++ "(");
                try self.emitTypeTy(self.facts.types.get(self.typeOf(sexp).?).optional);
                try self.w.writeAll(", .{ ");
                for (args, 0..) |arm, i| {
                    if (i > 0) try self.w.writeAll(", ");
                    try self.emitExpr(argValue(arm));
                }
                return self.w.writeAll(" })");
            },
            .arm_after => {
                try self.w.writeAll(rt(.afterArm) ++ "(");
                try self.emitArgs(sexp);
                return self.w.writeAll(")");
            },
            // An arm of `task.select`: the channel, and the value an arm
            // sends.
            .arm_recv, .arm_send, .arm_end => {
                const handle = ir.get(ir.Member.object(callee), .operand);
                try self.w.writeAll(switch (kind) {
                    .arm_recv => rt(.recvArm) ++ "(",
                    .arm_send => rt(.sendArm) ++ "(",
                    else => rt(.endArm) ++ "(",
                });
                const handle_ty = self.typeOf(handle) orelse return self.unsupported(handle, "an untyped channel");
                // A view of the channel itself (`!Chan[T]`) holds the address
                // of the value in its handle's allocation, the only place a
                // `Chan[T]` stands: the arm reaches that allocation, as one
                // through the handle does.
                const of_chan = kind != .arm_end and self.facts.types.get(self.facts.layout(.unwrapViews, handle_ty)) != .shared;
                if (of_chan) {
                    try self.w.writeAll("@as(*" ++ rt(.Shared) ++ "(");
                    try self.emitTypeTy(self.facts.layout(.unwrapViews, handle_ty));
                    try self.w.writeAll("), @alignCast(@fieldParentPtr(\"value\", ");
                }
                // A channel or task its select evaluated in the arm's turn is
                // read where it was held (`hoistSelf`).
                if (self.hoistedOf(handle)) |h| {
                    try self.w.print("{s}{s}", .{ h.name, if (self.varOf(handle, .self).?.by == .pointer) ".*" else "" });
                } else if (of_chan) {
                    try self.emitExpr(ir.Member.object(callee));
                } else try self.emitMemberBase(handle, handle_ty);
                if (of_chan) try self.w.writeAll(")))");
                // A task's end: the task alone, read where it is held.
                if (kind == .arm_end) return self.w.writeAll(")");
                try self.w.writeAll(", ");
                try self.emitArgs(sexp);
                // The place of the function an arm took before 0.7.7: kept
                // so that this release changes no program's Zig.
                return self.w.writeAll(if (kind == .arm_recv) "{})" else ", {})");
            },
            // `http.serve(<listener, f)`, `io.copy(!from, !to)`: the
            // runtime's own calls, which fill the slot as they fail.
            .http_serve, .io_copy => {
                const out = self.slotOf(sexp);
                try self.w.writeAll(if (kind == .http_serve) rt(.httpServe) ++ "(" else rt(.net) ++ ".copy(");
                try self.emitArgs(sexp);
                return self.w.print(", {s})", .{out});
            },
            // `xs.reduce(start, f)`: `rig.reduceInto(elems, start, f, slot)`.
            .reduce => {
                const out = self.slotOf(sexp);
                try self.w.writeAll(rt(.reduceInto) ++ "(");
                try self.emitElems(ir.Member.object(callee));
                try self.w.writeAll(", ");
                try self.emitArgs(sexp);
                return self.w.print(", {s})", .{out});
            },
            // `task.supervise(f, restarts: n, per: ns)`: isolated again and
            // again by the runtime, with each option or its default.
            .supervise => {
                const out = self.slotOf(sexp);
                try self.w.writeAll(rt(.superviseInto) ++ "(");
                try self.emitExpr(args[0]);
                for ([_][]const u8{ "restarts", "per" }, [_][]const u8{ "-1", "0" }) |name, default| {
                    try self.w.writeAll(", ");
                    const given = for (args[1..]) |a| {
                        if (std.mem.eql(u8, self.srcText(ir.Kwarg.name(a)), name)) break ir.Kwarg.value(a);
                    } else null;
                    if (given) |v| try self.emitExpr(v) else try self.w.writeAll(default);
                }
                return self.w.print(", {s})", .{out});
            },
            // `task.isolate(f)`: run apart by the runtime.
            // `par.map(?xs, f, limit: n)`, `par.each(!xs, f, limit: n)`, and
            // `par.push(!t, ?sizes, f, limit: n)`: run by the runtime, with no
            // limit but the workers' count when none is given;
            // `par.workers(!states, ?items, f)`, one task a state. Given
            // `cost:`, each is the runtime's form that takes it, before
            // the limit (`typecheck`'s parameters, in that order).
            .isolate, .par_map, .par_each, .par_workers, .par_push => {
                const out = self.slotOf(sexp);
                const costed = kind != .isolate and for (args) |a| {
                    if (a.isKind(.kwarg) and std.mem.eql(u8, self.srcText(ir.Kwarg.name(a)), "cost")) break true;
                } else false;
                try self.w.writeAll(switch (kind) {
                    .isolate => rt(.isolateInto) ++ "(",
                    .par_map => if (costed) rt(.parMapCostInto) ++ "(" else rt(.parMapInto) ++ "(",
                    .par_each => if (costed) rt(.parEachCostInto) ++ "(" else rt(.parEachInto) ++ "(",
                    .par_workers => if (costed) rt(.parWorkersCostInto) ++ "(" else rt(.parWorkersInto) ++ "(",
                    else => if (costed) rt(.parPushCostInto) ++ "(" else rt(.parPushInto) ++ "(",
                });
                try self.emitArgs(sexp);
                // With no `limit:`, one task per worker.
                const no_limit = switch (kind) {
                    .par_map, .par_each => args.len == @as(usize, 2) + @intFromBool(costed),
                    .par_push => args.len == @as(usize, 3) + @intFromBool(costed),
                    else => false,
                };
                if (no_limit) try self.w.writeAll(", 0");
                return self.w.print(", {s})", .{out});
            },
            // A set's waits, `>ts` and `<ts.wait_first()`, with no deadline
            // of their own: a deadline is the task's (`time.within`).
            // Each wait, a task's or a set's, takes the slot (`waitInto`,
            // `wait_allInto`, ...).
            .wait_all => {
                const out = self.slotOf(sexp);
                try self.emitMemberNamed(callee, "wait_all");
                return self.w.print("Into({s})", .{out});
            },
            .wait => {
                const out = self.slotOf(sexp);
                try self.emitExpr(callee);
                return self.w.print("Into({s})", .{out});
            },
            .plain => {
                try self.checkCallTarget(sexp);
                try self.emitExpr(callee);
                try self.w.writeAll("(");
                try self.emitArgs(sexp);
                return self.w.writeAll(")");
            },
            .elem, .simd_conversion, .task, .actor_spawn, .unclassified => return self.unsupported(sexp, "a call recorded as another form"),
        }
    }

    /// The record lowering made of call `call` (`lower.Module.callOf`):
    /// one it did not make is a call no checker walked, an internal
    /// error.
    fn callRecord(self: *Emitter, call: Sexp) Error!*const facts.lir.Call {
        return self.lowered.?.callOf(call) orelse self.unsupported(call, "a call lowering did not record");
    }

    /// A method of a built-in type that typecheck resolved as one emit
    /// lowers on its own (`Facts.builtinCallOf`): `x.is_empty()` of a
    /// built-in length is `x.len == 0`; a Cell holding a List answers the
    /// List's members; a set's `wait_first`, and a
    /// task's `cancel` through its type, take the slot
    /// (`wait_firstInto`); `get` of an array, a slice, or a `?String` is
    /// `rig.elementAt`; and `set`, `swap`, `compare_swap`, `add`, and
    /// `sub` change a Cell through any path to it, a mutable pointer
    /// (`emitCellAddress`).
    fn emitBuiltinCall(self: *Emitter, sexp: Sexp, callee: Sexp, b: facts.BuiltinCall) Error!void {
        const obj = ir.Member.object(callee);
        switch (b) {
            .is_empty => {
                try self.w.writeAll("(");
                try self.emitMemberNamed(callee, "len");
                return self.w.writeAll(" == 0)");
            },
            .list_push, .list_pop, .list_clear, .list_truncate, .list_get => {
                try self.emitCellPtr(obj);
                try self.w.writeAll(switch (b) {
                    .list_push => ".listPush(",
                    .list_pop => ".listPop(",
                    .list_clear => ".listClear(",
                    .list_truncate => ".listTruncate(",
                    else => ".listGet(",
                });
            },
            .into_slot => {
                const out = self.slotOf(sexp);
                try self.emitExpr(callee);
                try self.w.writeAll("Into(");
                // Called through its type, it is given the task or the
                // set first.
                try self.emitArgs(sexp);
                return self.w.print("{s}{s})", .{ if (ir.Call.args(sexp).len > 0) ", " else "", out });
            },
            .element_get => {
                try self.w.writeAll(rt(.elementAt) ++ "(");
                try self.emitBare(obj);
                try self.w.writeAll(", ");
            },
            .cell_change => {
                try self.emitCellAddress(obj);
                try self.w.print(".{f}(", .{ident(self.srcText(ir.Member.name(callee)))});
            },
        }
        try self.emitArgs(sexp);
        try self.w.writeAll(")");
    }

    /// `max(a, b)`, `min(a, b)`, and `clamp(x, lo, hi)`: of numbers,
    /// Zig's `@max` or `@min`, where a float's NaN loses to a number;
    /// otherwise the runtime's `rig.maxOf(T, a, b)`, `minOf`, or
    /// `clampOf`, which take their arguments and drop those they do not
    /// give back. `T` is the call's type, which each argument has.
    fn emitExtreme(self: *Emitter, sexp: Sexp, op: facts.Extreme) Error!void {
        const ty = self.typeOf(sexp) orelse return self.unsupported(sexp, "an untyped `max`, `min`, or `clamp`");
        const number = switch (self.facts.types.get(ty)) {
            .int, .float => true,
            else => false,
        };
        if (number and op != .clamp) {
            try self.writeAsOpen(ty);
            try self.w.writeAll(if (op == .max) "@max(" else "@min(");
        } else {
            try self.w.writeAll(switch (op) {
                .max => rt(.maxOf),
                .min => rt(.minOf),
                .clamp => rt(.clampOf),
            });
            try self.w.writeAll("(");
            try self.emitTypeTy(ty);
            try self.w.writeAll(", ");
        }
        try self.emitArgs(sexp);
        try self.w.writeAll(if (number and op != .clamp) "))" else ")");
    }

    /// In a self-checking build, a call of a Rig function or method that
    /// emit writes is one typecheck resolved (`Facts.callTargetOf`): the
    /// frame counts and inlining read that fact, so a call it lacked
    /// would land a frame no count saw.
    fn checkCallTarget(self: *Emitter, call: Sexp) Error!void {
        if (!self_check) return;
        if (self.facts.node(.callTargetOf, call)) |t| if (t == .function) return;
        if (self.facts.callsRigFunction(call)) return self.unsupported(call, "a call of a Rig function no check resolved (callTargetOf)");
    }

    /// A mutable pointer to the Cell `obj` denotes: a shared handle's
    /// value, or the Cell's address.
    fn emitCellPtr(self: *Emitter, obj: Sexp) Error!void {
        const ty = self.typeOf(obj) orelse return self.unsupported(obj, "this Cell");
        // The base of an assignment's target, held in its turn
        // (`hoistBase`), holds the pointer its write view is.
        if (self.hoistedOf(obj)) |h| {
            if (!self.isPtrViewTy(ty)) return self.unsupported(obj, "a held Cell base that is no pointer");
            if (self.facts.types.get(self.peelViews(ty)) == .shared) return self.w.print("(&{s}.*.value)", .{h.name});
            return self.w.print("({s})", .{h.name});
        }
        if (self.facts.types.get(self.peelViews(ty)) == .shared) {
            try self.w.writeAll("(&");
            try self.emitMemberBase(obj, ty);
            return self.w.writeAll(".value)");
        }
        try self.emitCellAddress(obj);
    }

    /// The address of the Cell `obj` denotes, a mutable pointer: a Cell
    /// lives only behind a shared handle, whose value is on the heap, and
    /// every read view of a value holding one is a mutable pointer
    /// (`emitViewPtrTy`).
    fn emitCellAddress(self: *Emitter, obj: Sexp) Error!void {
        if (try self.emitHeldAddress(obj)) return;
        const saved = self.read_place;
        defer self.read_place = saved;
        self.read_place = true;
        try self.w.writeAll("(");
        try self.emitAddressOf(viewedPlace(obj));
        try self.w.writeAll(")");
    }

    /// `!h` of a handle `h` that may not be written views the value the
    /// handle holds, not the handle (`typecheck.viewsHandle`), as its view
    /// records (the `handle` row): its address is on the heap, the
    /// pointer the view is, never `h`'s own. False, writing nothing, for
    /// any other view.
    fn emitHeldAddress(self: *Emitter, viewed: Sexp) Error!bool {
        if (!(viewed.isKind(.write) or viewed.isKind(.read))) return false;
        const view = self.facts.node(.viewOf, viewed) orelse return false;
        if (!view.has(.handle)) return false;
        try self.w.writeAll("(");
        try self.emitWriteViewPtr(viewed);
        try self.w.writeAll(")");
        return true;
    }

    /// `I32(x)` → `@as(i32, @intCast(@as(i64, x)))`, with the builtin
    /// chosen by the kinds of the two types; a signed integer converted to
    /// a narrower unsigned one goes through `openUnsignedCast`,
    /// `U32(x)` → `@as(u32, @intCast(@as(u64, @bitCast(@as(i64, x)))))`. Zig checks that the
    /// value fits in safe builds; `@trunc` truncates toward zero, and
    /// `rig.notNan` panics on a NaN.
    fn emitConversion(self: *Emitter, call: Sexp) Error!void {
        const target = self.typeOf(call) orelse return self.unsupported(call, "an untyped conversion");
        const arg = argValue(ir.Call.args(call)[0]);
        const arg_ty = self.typeOf(arg) orelse return self.unsupported(call, "this conversion");
        // A plain enum's value, converted when the program runs, where
        // Zig checks that it fits (the checker did for a constant one).
        if (self.isEnumTy(self.peelViews(arg_ty))) {
            try self.writeAsOpen(target);
            try self.w.writeAll("@intCast(@backingInt(" ++ rt(.rt) ++ "(");
            try self.emitBare(arg);
            return self.w.writeAll("))))");
        }
        // A slot's number, which Zig checks fits a narrower type.
        if (self.facts.types.get(self.peelViews(arg_ty)) == .slot) {
            try self.writeAsOpen(target);
            try self.w.writeAll(if (self.facts.types.get(target) == .int) "@intCast(" ++ rt(.rt) ++ "(" else "@floatFromInt(" ++ rt(.rt) ++ "(");
            try self.emitBare(arg);
            return self.w.writeAll(")))");
        }
        const from = switch (self.facts.types.get(self.peelViews(arg_ty))) {
            .int, .float => self.peelViews(arg_ty),
            .int_literal => self.facts.types.int_id,
            .float_literal => self.facts.types.float_id,
            else => return self.unsupported(call, "this conversion"),
        };
        const to_int = self.facts.types.get(target) == .int;
        // Constant arithmetic on literals converted to an integer type is
        // a value of it, which the checker made sure fits (it may not fit
        // `Int`).
        if (to_int and self.literalLeaves(arg)) if (self.facts.constIntOf(arg)) |v| {
            try self.writeAsOpen(target);
            return self.w.print("{d})", .{v});
        };
        const from_int = self.facts.types.get(from) == .int;
        // To an unsigned type, through `openUnsignedCast`.
        const unsigned = to_int and from_int and !self.facts.types.get(target).int.signed;
        const builtin = if (to_int) (if (from_int) "@intCast" else "@trunc") else (if (from_int) "@floatFromInt" else "@floatCast");
        const nan_check = to_int and !from_int;
        try self.writeAsOpen(target);
        const through = if (unsigned) try self.openUnsignedCast(arg, from, self.facts.types.get(target).int.width()) else false;
        if (!unsigned) try self.w.print("{s}({s}", .{ builtin, if (nan_check) rt(.notNan) ++ "(" else "" });
        try self.writeAsOpen(from);
        // A constant is converted at run time, where Zig checks it as Rig
        // does, not at compile time.
        const saved_rt = self.rt_names;
        defer self.rt_names = saved_rt;
        self.rt_names = true;
        try self.emitBare(arg);
        if (unsigned) {
            try self.w.writeAll(")");
            try self.closeUnsignedCast(through);
            return self.w.writeAll(")");
        }
        try self.w.writeAll(if (nan_check) "))))" else ")))");
    }

    /// `(|n| print n)()`: the closure is built and called in a block.
    fn emitInlineInvoke(self: *Emitter, call: Sexp) Error!void {
        const id = self.nextId();
        const name = try self.hiddenStorage(ir.Call.callee(call), .invoked, .owned, .{ .id = id });
        try self.w.print("__rig_inline_{d}: ", .{id});
        try self.openBrace();
        try self.writeIndent(self.indent);
        if (try self.emitStackClosure(name, ir.Call.callee(call))) {
            try self.w.writeAll("\n");
            try self.writeIndent(self.indent);
            try self.w.print("defer " ++ rt(.dropFields) ++ "(&{s});", .{name});
        }
        try self.w.writeAll("\n");
        try self.writeIndent(self.indent);
        try self.w.print("break :__rig_inline_{d} {s}.__rig_invoke(", .{ id, name });
        try self.emitArgs(call);
        try self.w.writeAll(");\n");
        try self.closeBrace();
    }

    /// What a call passes, in the order lowering recorded (`lir.Args`),
    /// and last the slot its `!` or `catch` gives a call that may fail
    /// with fields, when the callee takes one.
    fn emitArgs(self: *Emitter, call: Sexp) Error!void {
        return self.emitArgsAfter(call, false);
    }

    /// `emitArgs`, after something written before them (`lead`), from
    /// which the first is separated.
    fn emitArgsAfter(self: *Emitter, call: Sexp, lead: bool) Error!void {
        const rec = try self.need(self.lowered.?.argsOf(call), call);
        const args = ir.Call.args(call);
        var sep = lead;
        for (rec.slots) |slot| {
            if (sep) try self.w.writeAll(", ");
            sep = true;
            switch (slot) {
                .witness => |w| try self.writeWitness(w),
                .ct => try self.emitCtArgs(self.facts.node(.genericCallOf, call), self.facts.node(.ctArgsOf, call)),
                .arg => |ai| try self.emitArg(args[ai], rec.params[ai]),
                .default => |d| try self.emitDefault(self.facts.moduleWithSource(d.value.source) orelse return self.unsupported(call, "this default argument"), d.value.expr, d.param, false),
                .parts => |p| try self.emitDurationParts(args, p),
            }
        }
        if (self.takeFailSlot(call)) |s| if (rec.takes_fail) try self.w.print("{s}{s}", .{ if (sep) ", " else "", s });
    }

    /// A duration given by several units' keywords (`sema.DurationParts`):
    /// `rig.durationSum(T, .{ a, b })`, each part the `Int` of nanoseconds
    /// it counts, in the order written, packed as the `Duration?` its
    /// parameter takes when it is one.
    fn emitDurationParts(self: *Emitter, args: []const Sexp, p: facts.DurationParts) Error!void {
        if (p.opt != facts.type_invalid) try self.w.print(rt(.pack) ++ "({s}, ", .{try self.typeText(p.opt)});
        if (p.how == .folded) try self.w.writeAll("(");
        try self.w.writeAll(rt(.durationSum) ++ "(");
        if (p.ty == facts.type_invalid) try self.w.writeAll("i64") else try self.emitTypeTy(p.ty);
        try self.w.writeAll(", .{ ");
        for (p.args, 0..) |ai, k| {
            if (k > 0) try self.w.writeAll(", ");
            try self.emitBare(argValue(args[ai]));
        }
        try self.w.writeAll(" }");
        try self.writeDurationHow(p.how, false);
        try self.w.writeAll(")");
        try self.writeFoldBreak(p.how, if (p.args.len > 0) args[p.args[0]] else .nil);
        if (p.opt != facts.type_invalid) try self.w.writeAll(")");
    }

    /// How a duration form converts (`sema.DurationHow`, `rig.durationAs`):
    /// `.total`, `.clamped`, or, for one that joins its call's failure,
    /// the callee's own `range` error, and its `invalid` for a `Float`,
    /// which may not be finite, as a pair.
    fn writeDurationHow(self: *Emitter, how: facts.DurationHow, float: bool) Error!void {
        const into = switch (how) {
            .folded => |x| x,
            else => return self.w.print(", .{s}", .{@tagName(how)}),
        };
        const members: []const []const u8 = if (float) &.{ "range", "invalid" } else &.{"range"};
        try self.w.writeAll(if (float) ", .{ " else ", ");
        for (members, 0..) |m, k| {
            try self.w.writeAll(if (k > 0) ", error." else "error.");
            if (into.module.len == 0) try self.w.print("@\"{s}.{s}\"", .{ into.set, m }) else try self.w.print("@\"{s}.{s}.{s}\"", .{ into.module, into.set, m });
        }
        if (float) try self.w.writeAll(" }");
    }

    /// A conversion that joins its call's failure leaves the call with
    /// its error (`fold_label`).
    fn writeFoldBreak(self: *Emitter, how: facts.DurationHow, node: Sexp) Error!void {
        if (how != .folded) return;
        const label = self.fold_label orelse return self.unsupported(node, "a duration form whose failure joins no call");
        try self.w.print(" catch |__rig_fe| break :{s} __rig_fe)", .{label});
    }

    /// What a `catch |name|` handler starts with: `name` bound to the
    /// error captured as `tmp`. An error that carries fields is an owned
    /// local made of the code and its slot's fields, dropped where the
    /// handler ends unless moved; any other is the code itself.
    fn catchBinding(self: *Emitter, sym: SymbolId, name: Sexp, tmp: []const u8, slot: ?[]const u8) Error!Prelude {
        const ty = self.symType(sym) orelse self.facts.types.any_error_id;
        if (!self.isErrorValueTy(ty)) {
            const local = try self.declare(.{ .sym = sym, .ty = ty }, self.srcText(name));
            return .{ .err_capture = .{ .zig_name = local.zig_name, .tmp = tmp, .ty = ty } };
        }
        var l: Local = .{ .sym = sym, .ty = ty, .kind = self.holdOf(sym) };
        if (l.kind != null) l.guard = self.resourceGuard(sym);
        const stored = try self.declare(l, self.srcText(name));
        const expr = try self.fmt(rt(.ErrorValue) ++ ".taken({s}, &{s})", .{ tmp, slot orelse rt(.no_error_data) });
        return .{ .owned = try self.arena.allocator().dupe(OwnedBinding, &.{.{ .local = stored.*, .expr = expr }}) };
    }

    /// The code of the error value at `place`, as the Zig set of `ty`'s
    /// codes, so a `switch` on a declared set names every member.
    fn writeErrorCode(self: *Emitter, viewed: TypeId, place: []const u8) Error!void {
        const ty = self.peelViews(viewed);
        // A set parameter's code may be of any set, as `error`'s is.
        if (ty == self.facts.types.any_error_id or self.facts.layout(.isSetParam, ty)) return self.w.print("{s}.code", .{place});
        const saved = self.error_codes;
        self.error_codes = true;
        defer self.error_codes = saved;
        try self.w.writeAll("@as(");
        try self.emitTypeTy(ty);
        try self.w.print(", @errorCast({s}.code))", .{place});
    }

    /// The slot a `!` or `catch` gives `call`, taken by the one writing
    /// it; null where it gives none.
    fn takeFailSlot(self: *Emitter, call: Sexp) ?[]const u8 {
        const s = self.fail_slot orelse return null;
        if (!sameNode(s.call, call)) return null;
        self.fail_slot = null;
        return s.expr;
    }

    /// The slot a runtime task call is given for a failure's fields: the
    /// one a `!` or `catch` gives `call`, or `rig.no_slot`.
    fn slotOf(self: *Emitter, call: Sexp) []const u8 {
        return self.takeFailSlot(call) orelse rt(.no_slot);
    }

    /// The slot a `catch` gives its call `value` when the call may fail
    /// with fields: a block that holds it opens here, and the call is
    /// given it (`emitArgs`).
    /// `saved` is the slot given to a call around this one, given back
    /// when this one's block closes.
    const CatchSlot = struct { name: []const u8, label: []const u8, saved: @FieldType(Emitter, "fail_slot") };

    fn openCatchSlot(self: *Emitter, value: Sexp) Error!?CatchSlot {
        if (!self.failsWithFieldsCall(value)) return null;
        const id = self.nextId();
        const slot: CatchSlot = .{ .name = try self.fmt("__rig_fail_{d}", .{id}), .label = try self.fmt("__rig_fb_{d}", .{id}), .saved = self.fail_slot };
        try self.w.print("({s}: {{ var {s}: " ++ rt(.ErrData) ++ " = undefined; break :{s} ", .{ slot.label, slot.name, slot.label });
        self.fail_slot = .{ .call = value, .expr = try self.fmt(rt(.failSlot) ++ "(&{s})", .{slot.name}) };
        return slot;
    }

    fn closeCatchSlot(self: *Emitter, slot: ?CatchSlot) Error!void {
        const s = slot orelse return;
        self.fail_slot = s.saved;
        try self.w.writeAll("; })");
    }

    /// Whether `value`, the operand of a `!` or `catch`, is a call that
    /// may fail with fields, to which they give a slot.
    fn failsWithFieldsCall(self: *Emitter, value: Sexp) bool {
        if (!value.isKind(.call)) return false;
        if (self.failsWithFields(self.typeOf(value))) return true;
        // A maker's call checked as Rig compiles has its callee's `T!`
        // unwrapped: that `T!` says.
        if (self.facts.node(.constMakerReturns, value)) |r| return self.failsWithFields(r);
        // A function generic over its set takes the slot whatever set the
        // call binds, as a callable view of a fallible function does
        // (`emitCallableTy`).
        if (self.facts.node(.genericCallOf, value)) |g| if (g.fails_by_set) return true;
        // An API object's table entry for a fallible method takes the
        // slot, whatever its set, as a callable view does.
        if (self.facts.node(.dispatchOf, value)) |d| if (d == .dynamic) {
            const ty = self.typeOf(value) orelse return false;
            return self.facts.types.get(ty) == .fallible;
        };
        const f = self.facts.layout(.callableFn, self.typeOf(self.facts.node(.calleeOf, value)) orelse return false) orelse return false;
        return self.facts.types.get(f.returns) == .fallible;
    }

    /// A field or parameter default, `e`, declared in module `decl`: a
    /// literal, a constant, or (a field's, emitted in its own module's
    /// type) a constructor. A constant of another module than the one
    /// being emitted is reached through its file, which every module of
    /// the package can import.
    fn emitDefault(self: *Emitter, decl: Facts, e: Sexp, target: TypeId, field: bool) Error!void {
        // A default that becomes an optional where it goes (`liftOf`, in
        // its own module's types) is packed into each level of `target`
        // that goes through the helpers.
        if (!self.made(e, .lift)) if (decl.node(.liftOf, e)) |lift| {
            const saved = self.making(e, .lift);
            defer self.coercing = saved;
            const levels = facts.liftLevels(decl.types, lift);
            var into = target;
            while (self.facts.types.get(into) == .fallible) into = self.facts.types.get(into).fallible.ok;
            const opened = try self.openPacks(into, levels);
            try self.emitDefault(decl, e, target, field);
            for (0..opened) |_| try self.w.writeAll(")");
            return;
        };
        // A vector constant is a Zig `var` (`emitConst`), which Zig cannot
        // read when it compiles, so a field's default reads the value it
        // was made from, `__rig_init_<name>`, here or in the module named.
        if (field) if (decl.node(.typeOf, e)) |t| if (decl.types.get(t) == .simd) {
            if (e == .src) return self.w.print("__rig_init_{s}", .{rig.leafText(decl.source, e.src)});
            if (e.isKind(.member) and ir.Member.object(e) == .src) {
                const local = rig.leafText(decl.source, ir.Member.object(e).src);
                const name = rig.leafText(decl.source, ir.Member.name(e).src);
                for (0..decl.importCount()) |i| {
                    const imp = decl.importAt(i);
                    if (std.mem.eql(u8, imp.local_name, local)) return self.w.print("@import(\"{s}\").__rig_init_{s}", .{ imp.facts.zig_file, name });
                }
            }
            return self.unsupported(e, "this vector default");
        };
        // A member of an error set: `.name` or `E.name`.
        // It is a `rig.ErrorValue` with no fields where one goes.
        if (e.isKind(.enum_lit) or decl.node(.isErrorMember, e)) if (decl.node(.typeOf, e)) |t| if (decl.nominalDecl(t)) |set| if (set.symbol().flags.error_set) {
            const name = if (e.isKind(.member)) ir.Member.name(e) else ir.EnumLit.name(e);
            const value = self.isErrorValueTy(self.unwrapOptionals(target));
            try self.w.writeAll(if (value) rt(.ErrorValue) ++ ".of(error." else "error.");
            try writeErrorName(self.w, set.facts, set.symbol().name, rig.leafText(decl.source, name.src));
            if (value) try self.w.writeAll(", .{})");
            return;
        };
        // `:name`, a symbol of the one program-wide set.
        if (e.isKind(.symbol)) {
            self.uses_symbols = true;
            return self.w.print("__rig_sym.Symbol.@\"{s}\"", .{rig.leafText(decl.source, ir.Symbol.name(e).src)});
        }
        // A float literal, or its negation: its value in the type it
        // fills, as every literal is written (`writeFloatValue`).
        const number = if (e.isKind(.neg)) ir.Neg.operand(e) else e;
        if (number == .src and facts.syntax.isFloatLiteralText(rig.leafText(decl.source, number.src))) {
            const text = rig.leafText(decl.source, number.src);
            if (e.isKind(.neg)) try self.w.writeAll("-");
            if (target != facts.type_invalid) return self.writeFloatValue(text, target);
            // An array fill's value, of its own type in its module.
            const t = decl.node(.typeOf, number);
            const single = if (t) |ty| decl.types.get(ty) == .float and decl.types.get(ty).float.bits == 32 else false;
            return if (single) self.writeFloatAs(f32, text) else self.writeFloatAs(f64, text);
        }
        if (isDefaultLiteralNode(decl.source, e)) {
            if (self_check and e == .src) if (decl.node(.typeOf, e)) |t| if (decl.nominalDecl(t) != null and decl.node(.isNoneLeaf, e)) return self.unsupported(e, "`none` with an enum type");
            return writeLiteral(self.w, self.arena.allocator(), decl.source, e);
        }
        // `String()`, and `String("…")`, which a `String` default written
        // as a literal is, made each time the default is filled in.
        if (e.isKind(.call) and decl.node(.stringCall, e) == .new) {
            const args = ir.Call.args(e);
            if (args.len == 0) return self.w.writeAll(rt(.String) ++ ".empty");
            try self.w.writeAll(rt(.String) ++ ".of(.{ ");
            try self.emitDefault(decl, args[0], facts.type_invalid, field);
            return self.w.writeAll(" })");
        }
        if (decl.same(self.facts)) {
            const saved = self.keep_comptime;
            defer self.keep_comptime = saved;
            self.keep_comptime = true;
            return self.emitBare(e);
        }
        // A group's field's default from another module (a field's default
        // is a literal, a constant, `T()`, or `[n of x]`): `T()` is the
        // value its fields' defaults make, and `[n of x]` the array of `x`,
        // each as the parameter's type takes it.
        if (e.isKind(.call) and ir.Call.args(e).len == 0) {
            // A default made as the program runs (`made_defaults`) is a
            // field's, made by its constructor (`emitFieldInit`): the
            // checker rejects one as a parameter's or an option's, so
            // none reaches here.
            if (decl.madeDefault(e)) return self.unsupported(e, "a default made as the program runs, filled in by a call");
            return self.w.writeAll(".{}");
        }
        if (e.isKind(.array_fill)) {
            try self.w.writeAll("@splat(");
            try self.emitDefault(decl, ir.ArrayFill.value(e), facts.type_invalid, field);
            return self.w.writeAll(")");
        }
        if (e.isKind(.member)) {
            const obj = ir.Member.object(e);
            const name = rig.leafText(decl.source, ir.Member.name(e).src);
            if (decl.intLimit(e)) |limit| return self.w.print("{d}", .{limit.v});
            const module = if (decl.node(.symbolOf, obj)) |id| decl.symbols.items[id].kind == .module else false;
            if (!module) if (decl.node(.typeOf, e)) |t| if (decl.types.get(t) == .float) {
                // A float type's limit, named through the type or an
                // alias of it, this module's or an imported one.
                const bits = decl.types.get(t).float.bits;
                const limit = if (std.mem.eql(u8, name, "min")) "-std.math.floatMax" else if (std.mem.eql(u8, name, "nan")) "std.math.nan" else if (std.mem.eql(u8, name, "inf")) "std.math.inf" else "std.math.floatMax";
                return self.w.print("{s}(f{d})", .{ limit, if (bits == 0) 64 else bits });
            };
            if (obj != .src) return self.unsupported(e, "this default value");
            const local = rig.leafText(decl.source, obj.src);
            for (0..decl.importCount()) |i| {
                const imp = decl.importAt(i);
                if (std.mem.eql(u8, imp.local_name, local)) return self.w.print("@import(\"{s}\").{f}", .{ imp.facts.zig_file, ident(name) });
            }
            return self.unsupported(e, "a default from an unresolved module");
        }
        return self.w.print("@import(\"{s}\").{f}", .{ decl.zig_file, ident(rig.leafText(decl.source, e.src)) });
    }

    /// The argument filling a parameter of type `param`: a `!T` parameter
    /// receives a pointer.
    fn emitArg(self: *Emitter, arg: Sexp, param: ?TypeId) Error!void {
        const value = argValue(arg);
        // A temporary array viewed as a slice: its address, which lives
        // through the call.
        if (self.facts.node(.viewsTempArray, value)) {
            // Where Zig holds it, unless the call evaluated it first.
            if (self.hoistedOf(value) == null) try self.zigTemporary(value);
            try self.w.writeAll("&");
            return self.emitBare(value);
        }
        if (param) |t| if (self.isPtrViewTy(t)) return self.emitWriteViewPtr(value);
        try self.emitBareAs(value, param);
    }

    /// A call's compile-time arguments, `given` in its bracket list: for a
    /// generic function, a type argument (inferred or given) where it
    /// takes one.
    fn emitCtArgs(self: *Emitter, generic: ?facts.GenericCall, given: []const Sexp) Error!void {
        for (0..if (generic) |g| g.type_args.len else given.len) |j| {
            if (j > 0) try self.w.writeAll(", ");
            const ty = if (generic) |g| g.type_args[j] else facts.type_invalid;
            // A set parameter takes the set's Zig error set, not its value.
            const saved = self.error_codes;
            defer self.error_codes = saved;
            if (generic) |g| if (j < 64 and g.sets & (@as(u64, 1) << @intCast(j)) != 0) {
                self.error_codes = true;
            };
            if (ty != facts.type_invalid) try self.emitTypeTy(ty) else try self.emitComptime(given[j]);
            if (generic) |g| for (g.witnesses) |aw| if (aw.arg == j) {
                try self.w.writeAll(", ");
                try self.writeWitness(aw.witness);
            };
            if (generic) |g| try self.writePlainArgs(g.plain, j);
        }
    }

    /// A compile-time argument: a value Zig knows at compile time.
    fn emitComptime(self: *Emitter, arg: Sexp) Error!void {
        const saved = self.keep_comptime;
        defer self.keep_comptime = saved;
        self.keep_comptime = true;
        try self.emitBare(arg);
    }

    /// Whether an operand tested against `none` or a bare `.variant` is
    /// a value made there that no slot holds, which the test drops. Any
    /// other operand is read where it is.
    fn dropsWhenTested(self: *Emitter, e: Sexp) Error!bool {
        return (try self.answers(e)).drops_when_tested;
    }

    /// Whether `e` is read from storage, not made for its context: a
    /// place, a part of a value made here, or a view (`Hands.hasStorage`).
    fn hasStorage(self: *Emitter, e: Sexp) Error!bool {
        const kind = (try self.answers(e)).hands;
        return (facts.Hands{ .kind = kind }).hasStorage();
    }

    /// What lowering decided of assignment or declaration `set`, kept on
    /// its step (`lower.Module.assignOf`).
    fn assignOf(self: *Emitter, set: Sexp) Error!facts.lir.Assign {
        return self.need(self.lowered.?.assignOf(set), set);
    }

    /// The step of assignment, declaration, loop, or `match` `node`
    /// (`lower.Module.stepOf`), which keeps what lowering decided of it.
    fn stepOf(self: *Emitter, node: Sexp) Error!*const facts.lir.Step {
        return self.need(self.lowered.?.stepOf(node), node);
    }

    /// Whether binding `name` of a `match` arm's pattern holds the address
    /// of what it binds (`lir.Var.by_address`).
    fn byAddress(self: *Emitter, name: Sexp) Error!bool {
        const sym = self.facts.node(.symbolOf, name) orelse return self.unsupported(name, "an unresolved binding");
        return (try self.need(self.lowered.?.bindingOf(sym), name)).by_address;
    }

    /// What lowering decided of `node` (`lower.Module.answersOf`).
    fn answers(self: *Emitter, node: Sexp) Error!facts.lir.Answers {
        return self.need(self.lowered.?.answersOf(node), node);
    }

    /// Evaluate the self of a method call whose arguments are hoisted
    /// into `__rig_recv_N` first, or the callee it evaluates in its place
    /// into `__rig_fn_N` (`heldFirst`), so it runs before them, as
    /// written: the address of a place, or a temporary value, dropped
    /// after the call. Zig follows a pointer to a struct for a method,
    /// but neither one to a handle nor one to a callee.
    fn hoistSelf(self: *Emitter, call: Sexp, first: facts.lir.Args.Self, id: u32) Error!void {
        const hold = first.hold;
        // View sigils on a self are implicit in Zig's method calls.
        const recv = first.node;
        const writes = self.facts.node(.selfWrites, call);
        // Held as written below: an address, a value made here, or a
        // copy of a callee in one.
        const name = try self.hiddenStorage(recv, first.kind, hold.by(try self.hasStorage(recv)), .{ .id = id });
        const deref = first.kind == .invoked or self.reachesHandle(self.typeOf(recv));
        try self.writeIndent(self.indent);
        // A value that branches is held as the address of the leaf it
        // takes, and a value kept in its statement's slot, or a part of
        // one, as its address there: never a copy, which the call's block
        // would end while the result may still view it.
        if (hold == .leaf or hold == .slot) {
            try self.w.print("const {s} = ", .{name});
            if (hold == .leaf) try self.emitLeafPtr(recv, self.typeOf(recv).?) else try self.emitSlotAddress(recv);
            try self.w.writeAll(";\n");
            return self.hoisted.append(self.allocator, .{ .node = recv, .name = name, .ptr = deref });
        }
        if (hold == .place) {
            const saved = self.read_place;
            defer self.read_place = saved;
            self.read_place = !writes;
            try self.w.print("const {s} = ", .{name});
            try self.emitAddressOf(recv);
            try self.w.writeAll(";\n");
            return self.hoisted.append(self.allocator, .{ .node = recv, .name = name, .ptr = deref });
        }
        const ty = self.typeOf(recv);
        const ptr = if (ty) |t| self.isPtrViewTy(t) else false;
        const kind = try self.dropOf(recv, first.kind);
        try self.w.print("{s} {s}", .{ if (kind == .value or kind == .optional or (writes and !ptr)) "var" else "const", name });
        if (ty) |t| {
            try self.w.writeAll(": ");
            try self.emitTypeTy(t);
        }
        try self.w.writeAll(" = ");
        try self.emitBare(recv);
        try self.w.writeAll(";\n");
        if (kind == .value or kind == .optional or (writes and !ptr)) try self.poisonAtExit(name);
        // Sema rejects a viewed temporary self that owns a resource
        // (a consumed one is held as an argument is, `hoist`), so only a
        // value holding a type parameter gets here (`@twice()` of a
        // `Wrap[T]`): plain data in every instance sema accepts, dropped
        // like a resource in the generic body.
        if (kind) |k| {
            try self.writeIndent(self.indent);
            try self.w.writeAll("defer ");
            try self.writeDrop(name, k);
            try self.w.writeAll(";\n");
        }
        try self.hoisted.append(self.allocator, .{ .node = recv, .name = name });
    }

    /// The self and the arguments of `call`, a call whose arguments are
    /// evaluated first, each into its storage in the block being
    /// emitted, which `emitCallDirect` then reads (`hoisted`). Those of
    /// `task.select` are its arms' own, which live until the select
    /// returns.
    fn hoistParts(self: *Emitter, call: Sexp, id: u32) Error!void {
        if (self.facts.node(.isSelect, call)) {
            for (ir.Call.args(call)) |arm| try self.hoistParts(argValue(arm), self.nextId());
            return;
        }
        const rec = try self.need(self.lowered.?.argsOf(call), call);
        const fields = try self.buildsValue(call);
        if (rec.self) |s| if (s.hold == .consumed) {
            try self.hoist(.{ .node = s.node, .name = try self.hiddenStorage(s.node, .self, .owned, .{ .id = id }), .flag = try self.fmt("__rig_live_{d}_recv", .{id}) }, null, null, false);
        } else try self.hoistSelf(call, s, id);
        for (ir.Call.args(call), 0..) |a, ai| {
            const value = argValue(a);
            if (self.varOf(value, .argument) == null) continue;
            try self.hoist(.{ .node = value, .name = "", .flag = try self.fmt("__rig_live_{d}_{d}", .{ id, ai }) }, .{ .pair = .{ id, @intCast(ai) } }, rec.params[ai], fields);
        }
    }

    /// Evaluate `h.node`, the argument for a parameter of type `param` (or
    /// a field value when the call `fields` builds a value), into the
    /// temporary `h.name`. One that owns a resource is dropped at the end
    /// of the call's block unless the call takes it, clearing `h.flag`.
    /// An argument's storage is named here (`suffix`), held as it is
    /// written: a self the method consumes comes named.
    fn hoist(self: *Emitter, h_in: Hoisted, suffix: ?StorageSuffix, param: ?TypeId, fields: bool) Error!void {
        var h = h_in;
        // A consumed self (no suffix: its storage is named) is a value
        // of its own; an argument is held as the plan decided.
        const hold: facts.ArgumentHold = if (suffix == null) .value else try self.need((try self.answers(h.node)).argument_hold, h.node);
        if (hold == .closure or hold == .callable) {
            const fn_ty = self.facts.node(.callableOf, h.node).?;
            if (suffix) |sx| h.name = try self.hiddenStorage(h.node, .argument, .owned, sx);
            if (hold == .closure) return self.hoistClosure(h, fn_ty);
            // The `rig.FnRef` has the type Zig gives it.
            try self.writeIndent(self.indent);
            try self.w.print("const {s} = ", .{h.name});
            try self.emitViewedCallable(h.node, fn_ty);
            try self.w.writeAll(";\n");
            return self.hoisted.append(self.allocator, .{ .node = h.node, .name = h.name });
        }
        // A duration form is held as what it becomes (`sema.Duration`).
        const ty = if (self.facts.node(.durationOf, h.node)) |d| d.written(self.facts.types.int_id) else self.typeOf(h.node);
        const ptr = if (param) |t| self.isPtrViewTy(t) else false;
        // A value passed as the view its parameter expects is held as that
        // view, of the parameter's type, which owns nothing.
        const viewed = hold == .viewed;
        // Held as a view, or a temporary array viewed in its slot, it owns
        // nothing to drop (`Var.drop`).
        const kind = try self.dropOf(h.node, if (suffix == null) .self else .argument);
        if (suffix) |sx| h.name = try self.hiddenStorage(h.node, .argument, if (ptr or viewed) .pointer else .owned, sx);
        try self.writeIndent(self.indent);
        try self.w.print("{s} {s}", .{ if (kind == .value or kind == .optional) "var" else "const", h.name });
        // The value alone may have no Zig type (`.empty`, `null`, a
        // literal). A view read through (`SemContext.readsThrough`: where
        // the parameter or field takes the value, including from a name,
        // field, or element that holds the view) is read here, in argument
        // order. A value viewed has the parameter's type.
        const shown: ?TypeId = if (viewed) param else ty;
        // A part of a duration given by several units is an `i128` of
        // nanoseconds (`sema.Duration.part`).
        const part = if (self.facts.node(.durationOf, h.node)) |d| d.part else false;
        if (part) {
            try self.w.writeAll(": i128");
        } else if (shown) |t| if (!ptr) {
            try self.w.writeAll(": ");
            try self.emitTypeTy(if (self.facts.node(.readsThrough, h.node) and self.isPtrViewExpr(h.node)) self.peelViews(t) else t);
        };
        try self.w.writeAll(" = ");
        if (fields) try self.emitStored(h.node) else if (self.facts.node(.viewsTempArray, h.node)) try self.emitBare(h.node) else try self.emitArg(h.node, param);
        try self.w.writeAll(";\n");
        if (kind == .value or kind == .optional) try self.poisonAtExit(h.name);
        const k = kind orelse return self.hoisted.append(self.allocator, .{ .node = h.node, .name = h.name });
        try self.line("var {s} = true;", .{h.flag});
        try self.writeIndent(self.indent);
        try self.w.print("defer if ({s}) ", .{h.flag});
        try self.writeDrop(h.name, k);
        try self.w.writeAll(";\n");
        try self.hoisted.append(self.allocator, h);
    }

    /// The address of `e` in its statement's slot (`keptInSlot`).
    fn emitSlotAddress(self: *Emitter, e: Sexp) Error!void {
        const saved = self.read_place;
        defer self.read_place = saved;
        self.read_place = true;
        try self.w.writeAll("&(");
        if (self.dropsTemp(e)) try self.emitBare(e) else try self.emitPlace(e);
        try self.w.writeAll(")");
    }

    /// The temporary an argument or self was evaluated into, if it was.
    fn hoistedOf(self: *Emitter, e: Sexp) ?Hoisted {
        var i = self.hoisted.items.len;
        while (i > 0) {
            i -= 1;
            const h = self.hoisted.items[i];
            if (sameNode(h.node, e)) return h;
        }
        return null;
    }

    /// A call whose arguments become the fields of the value it builds:
    /// a constructor or a variant.
    fn buildsValue(self: *Emitter, call: Sexp) Error!bool {
        return switch ((try self.callRecord(call)).kind) {
            .variant, .error_member, .variant_member, .foreign_object, .instance, .constructor => true,
            else => false,
        };
    }

    /// A call `emitCall` lowers with `emitConstructor`, whose Zig spells
    /// the value's type.
    fn isConstructorCall(self: *Emitter, e: Sexp) Error!bool {
        return e.isKind(.call) and (try self.callRecord(e)).kind == .constructor;
    }

    /// Constructor call `Name(field: v, ...)`: a struct literal typed by
    /// sema (a generic type's arguments come from the call's type).
    fn emitConstructor(self: *Emitter, call: Sexp, sym_id: SymbolId) Error!void {
        if (self.facts.symbols.items[sym_id].kind != .generic_type) if (self.typeOf(call)) |ty| if (self.facts.layout(.namedNoneOf, ty) != null) return self.emitNamedNoneConstructor(call, sym_id);
        if (self.facts.symbols.items[sym_id].kind == .generic_type) {
            const ty = self.typeOf(call) orelse return self.unsupported(call, "an untyped generic constructor");
            try self.emitTypeTy(ty);
        } else {
            try self.writeNominalName(sym_id);
        }
        try self.emitFieldInit(ir.Call.args(call), self.facts.symbols.items[sym_id].fields orelse &.{}, if (self.typeOf(call)) |t| self.declOf(t) else null);
    }

    /// The members of the object or enum type `ty` is declared as.
    fn declFields(self: *Emitter, ty: TypeId) []const facts.Field {
        const decl = self.facts.nominalDecl(ty) orelse return &.{};
        return decl.symbol().fields orelse &.{};
    }

    /// The type a constructor's bracket list gives (`List[Int]()`), before
    /// the decl literal that builds it.
    fn emitGivenType(self: *Emitter, call: Sexp) Error!void {
        const inst = self.facts.node(.instanceOf, ir.Call.callee(call)) orelse return;
        if (inst == .type) try self.emitTypeTy(inst.type);
    }

    /// `{ .a = x, ... }` from keyword arguments, or from the one
    /// positional argument of a type or variant whose `fields` hold one
    /// data field.
    /// A field the arguments leave out whose default is made as the
    /// program runs (`Facts.madeDefault`) is made here, as written in
    /// `decl`, the module that declares `fields`.
    fn emitFieldInit(self: *Emitter, args: []const Sexp, fields: []const facts.Field, decl: ?MadeIn) Error!void {
        var sole: ?facts.Field = null;
        for (fields) |f| {
            if (f.is_method or f.is_variant) continue;
            sole = if (sole == null) f else null;
            if (sole == null) break;
        }
        try self.w.writeAll("{");
        for (args, 0..) |a, i| {
            try self.w.writeAll(if (i == 0) " " else ", ");
            if (!a.isKind(.kwarg)) {
                const f = sole orelse return self.unsupported(a, "a positional field");
                try self.w.print(".{f} = ", .{ident(f.name)});
                try self.emitStored(a);
                continue;
            }
            try self.w.print(".{f} = ", .{ident(self.srcText(ir.Kwarg.name(a)))});
            try self.emitStored(ir.Kwarg.value(a));
        }
        var n = args.len;
        if (decl) |in| for (fields) |f| {
            if (f.is_method or f.is_variant) continue;
            const value = f.default orelse continue;
            if (!in.facts.madeDefault(value) or self.givenField(args, f.name, sole)) continue;
            try self.w.writeAll(if (n == 0) " " else ", ");
            n += 1;
            try self.w.print(".{f} = ", .{ident(f.name)});
            try self.emitMadeField(in, f, value);
        };
        try self.w.writeAll(if (n > 0) " }" else "}");
    }

    /// The value of field `f` whose default `value` is made as the
    /// program runs, of the object `in` names: a `String` is made as
    /// written, `rig.String.of(.{ "…" })`; an object by the maker its type
    /// has (`emitMade`), named through the field's type, which the
    /// default's own text may write with the type's parameters. A field
    /// that is an optional packs it.
    fn emitMadeField(self: *Emitter, in: MadeIn, f: facts.Field, value: Sexp) Error!void {
        const field_ty = try self.fmt("@FieldType({s}, \"{s}\")", .{ if (in.this) "@This()" else try self.typeText(in.ty), f.name });
        const opt = switch (in.facts.types.get(f.ty)) {
            .optional => |inner| if (in.facts.types.get(inner) == .optional) return self.unsupported(value, "a default made as the program runs of an optional of an optional") else true,
            else => false,
        };
        if (opt) try self.w.print(rt(.pack) ++ "({s}, ", .{field_ty});
        if (value.isKind(.call) and ir.Call.args(value).len > 0) {
            // Its lift to the optional is the pack written here.
            const saved = self.making(value, .lift);
            defer self.coercing = saved;
            try self.emitDefault(in.facts, value, facts.type_invalid, true);
        } else if (opt) {
            try self.w.print(rt(.Payload) ++ "({s})." ++ runtime_names.decl(.made) ++ "()", .{field_ty});
        } else try self.w.print("{s}." ++ runtime_names.decl(.made) ++ "()", .{field_ty});
        if (opt) try self.w.writeAll(")");
    }

    /// Whether `args` give field `name`: by name, or as the one
    /// positional argument of a type whose one data field is `sole`.
    fn givenField(self: *Emitter, args: []const Sexp, name: []const u8, sole: ?facts.Field) bool {
        for (args) |a| {
            if (!a.isKind(.kwarg)) {
                if (sole != null and std.mem.eql(u8, sole.?.name, name)) return true;
                continue;
            }
            if (std.mem.eql(u8, self.srcText(ir.Kwarg.name(a)), name)) return true;
        }
        return false;
    }

    /// Where a constructor's fields made as the program runs are made
    /// (`emitFieldInit`): the module that declares them, and the Zig type
    /// of the value, `ty`, or the type being declared, `@This()`.
    const MadeIn = struct { facts: Facts, ty: TypeId = facts.type_invalid, this: bool = false };

    /// `MadeIn` of object type `ty`.
    fn declOf(self: *Emitter, ty: TypeId) ?MadeIn {
        const decl = self.facts.nominalDecl(ty) orelse return null;
        return .{ .facts = decl.facts, .ty = ty };
    }

    /// A constructor of an object that names its none (`none id == 0`):
    /// its field's value, checked to be some other value. The object is
    /// this module's `sym_id`, or another module's, named by its type.
    fn emitNamedNoneConstructor(self: *Emitter, call: Sexp, sym_id: ?SymbolId) Error!void {
        const args = ir.Call.args(call);
        const ty = self.typeOf(call).?;
        const none = self.facts.layout(.namedNoneOf, ty).?;
        const decl = self.facts.nominalDecl(ty).?.symbol();
        const name = decl.name;
        const value = if (none.variant) |v| try self.fmt(".{s}", .{v}) else try self.fmt("{d}", .{none.value});
        const why = try self.fmt("a `{s}` never holds `{s}` {s}, which is what a `{s}?` holds for `none`", .{ name, none.field, value, name });
        try self.w.writeAll(rt(.notNone) ++ "(");
        if (sym_id) |id| try self.writeNominalName(id) else try self.emitTypeTy(ty);
        try self.w.print(", \"{f}\", ", .{std.zig.fmtString(why)});
        if (sym_id) |id| try self.writeNominalName(id) else try self.emitTypeTy(ty);
        try self.emitFieldInit(args, decl.fields orelse &.{}, self.declOf(ty));
        try self.w.writeAll(")");
    }

    /// `List()` / `List(capacity: n)` / `List(a)`: a decl literal of the
    /// type sema gave it, which a `catch` or `??` handler cannot take from
    /// its result location. `List(a)` copies the elements of the array or
    /// slice `a` (`fromSlice`).
    fn emitListConstruction(self: *Emitter, call: Sexp) Error!void {
        const args = ir.Call.args(call);
        try self.emitTypeTy(self.typeOf(call) orelse return self.unsupported(call, "an untyped List construction"));
        if (args.len == 1 and !args[0].isKind(.kwarg)) {
            const arg_ty = self.peelViews(self.typeOf(args[0]) orelse return self.unsupported(call, "an untyped List source"));
            try self.w.writeAll(".fromSlice(");
            if (self.facts.types.get(arg_ty) == .array) {
                try self.w.writeAll("&");
                try self.emitBare(args[0]);
            } else try self.emitBare(args[0]);
            return self.w.writeAll(")");
        }
        if (args.len == 1) {
            try self.w.writeAll(".initCapacity(");
            try self.emitBare(ir.Kwarg.value(args[0]));
            return self.w.writeAll(")");
        }
        try self.w.writeAll(".empty");
    }

    /// `Table()`: its `n` slots reserved or made as it runs (`rig.Table`).
    fn emitTableConstruction(self: *Emitter, call: Sexp) Error!void {
        try self.emitTypeTy(self.typeOf(call) orelse return self.unsupported(call, "an untyped Table construction"));
        try self.w.writeAll(".init()");
    }

    /// `Signal(v)`.
    fn emitSignalConstruction(self: *Emitter, call: Sexp) Error!void {
        const args = ir.Call.args(call);
        if (args.len != 1) return self.unsupported(call, "this Signal construction");
        try self.emitGivenType(call);
        try self.w.writeAll(".init(");
        try self.emitBare(argValue(args[0]));
        try self.w.writeAll(")");
    }

    /// `^v`: `v` moved into a new heap allocation. `^[n of x]` fills the
    /// allocation itself (`lower.fillsInPlace`).
    fn emitBox(self: *Emitter, sexp: Sexp) Error!void {
        try self.emitTypeTy(self.typeOf(sexp) orelse return self.unsupported(sexp, "an untyped box"));
        if ((try self.answers(sexp)).fills_in_place) {
            try self.w.writeAll(".fill(");
            try self.emitBare(ir.ArrayFill.value(ir.Box.operand(sexp)));
            return self.w.writeAll(")");
        }
        try self.w.writeAll(".init(");
        try self.emitStored(ir.Box.operand(sexp));
        try self.w.writeAll(")");
    }

    /// `E.name(fields...)`: a member of error set `set` with fields. Where
    /// it fails out of the function, its fields go through `__out` and its
    /// code is what the function fails with (`rig.failWith`); anywhere
    /// else it is a `rig.ErrorValue` holding them.
    fn emitErrorMember(self: *Emitter, call: Sexp, set: TypeId, vname: []const u8) Error!void {
        const payload = self.variantPayload(set, vname) orelse return self.unsupported(call, "this error member");
        const failing = self.fun.has_out and self.facts.node(.isFailingLeaf, call);
        if (failing) try self.w.print("@errorCast(" ++ rt(.failWith) ++ "({s}, ", .{self.fun.out_name}) else try self.w.writeAll(rt(.ErrorValue) ++ ".of(");
        try self.writeError(set, vname, call);
        try self.w.writeAll(", @as(");
        try self.emitMemberFieldsTy(set, vname);
        try self.w.writeAll(", .");
        try self.emitFieldInit(ir.Call.args(call), payload, null);
        try self.w.writeAll(if (failing) ")))" else "))");
    }

    /// Whether a function returning `ret` may fail with fields: its set
    /// has a member with fields, or it may fail with any error in a program
    /// that declares one.
    fn failsWithFields(self: *Emitter, ret: ?TypeId) bool {
        const r = ret orelse return false;
        const t = self.facts.types.get(r);
        return t == .fallible and self.isErrorValueTy(t.fallible.set);
    }

    /// `.variant(args)` → `.{ .variant = .{ .field = value, ... } }`. A
    /// member of the error set the checker gave it is the error value
    /// `E.name(args)` is.
    fn emitVariantLit(self: *Emitter, call: Sexp) Error!void {
        const vname = self.srcText(ir.EnumLit.name(ir.Call.callee(call)));
        if (self.typeOf(call)) |t| if (self.isErrorSetTy(t)) {
            const set = self.peelViews(t);
            const payload = self.variantPayload(set, vname) orelse return self.unsupported(call, "this error member");
            if (payload.len > 0) return self.emitErrorMember(call, set, vname);
            return self.writeErrorMemberValue(set, vname, call);
        };
        if (ir.Call.args(call).len == 0) return self.writeEnumLiteral(call, vname);
        const enum_ty = self.typeOf(call) orelse return self.unsupported(call, "an untyped variant");
        if (!self.facts.node(.isTypedLiteral, call)) return self.emitVariantPayload(call, enum_ty, vname);
        try self.writeAsOpen(enum_ty);
        try self.emitVariantPayload(call, enum_ty, vname);
        try self.w.writeAll(")");
    }

    /// `.name`, written with its enum's type where the checker recorded
    /// that Zig cannot give it one (`isTypedLiteral`).
    fn writeEnumLiteral(self: *Emitter, node: Sexp, name: []const u8) Error!void {
        const ty = if (self.facts.node(.isTypedLiteral, node)) self.typeOf(node) else null;
        if (ty) |t| try self.writeAsOpen(t);
        try self.w.print(".{f}", .{ident(name)});
        if (ty != null) try self.w.writeAll(")");
    }

    fn emitVariantPayload(self: *Emitter, call: Sexp, enum_ty: TypeId, vname: []const u8) Error!void {
        const args = ir.Call.args(call);
        const payload = self.variantPayload(enum_ty, vname) orelse return self.unsupported(call, "this variant");
        try self.w.print(".{{ .{f} = .", .{ident(vname)});
        try self.emitFieldInit(args, payload, null);
        try self.w.writeAll(" }");
    }

    /// `print(a, b)`: the runtime writes each value the way Rig spells it.
    /// It reads a place that owns storage when it is called, after every
    /// argument has run, as the ownership checker holds it
    /// (`holdRead`): such a place goes by address, so a later argument
    /// that changes it through a Cell leaves no copy of what it frees.
    /// Plain data is copied whole where it is read. The call takes print's
    /// pieces: the arguments, a space between two, and the newline
    /// (`rig.print(.{ a, " ", &b, "\n" })`), which the runtime writes as
    /// straight-line code once every argument has run.
    fn emitPrint(self: *Emitter, args: []const Sexp) Error!void {
        try self.w.writeAll(rt(.print) ++ "(");
        try self.emitPrintArgs(args, print_text);
        try self.w.writeAll(")");
    }

    /// `warn(a, b)`: `print`'s pieces, which the runtime writes to
    /// stderr once stdout is flushed.
    fn emitWarn(self: *Emitter, args: []const Sexp) Error!void {
        try self.w.writeAll(rt(.warn) ++ "(");
        try self.emitPrintArgs(args, print_text);
        try self.w.writeAll(")");
    }

    /// `panic(a, b)`: `print`'s pieces after the place it stands
    /// (`file.rig:L:C: panic: `), which the runtime writes to stderr once
    /// stdout is flushed, and then ends the program.
    fn emitPanic(self: *Emitter, node: Sexp) Error!void {
        try self.enterLine(node);
        defer self.leaveLine() catch {};
        const pos = self.facts.node(.startOf, node);
        const at = self.file.locate(pos);
        const lc = diag.lineCol(at.text, pos - at.start);
        const prefix = try self.fmt("{s}:{d}:{d}: panic: ", .{ at.path, lc.line, lc.col });
        var text = print_text;
        text.start = try self.fmt("\"{f}\"", .{std.zig.fmtString(prefix)});
        try self.w.writeAll(rt(.fail) ++ "(");
        try self.emitPrintArgs(ir.Panic.args(node), text);
        try self.w.writeAll(")");
    }

    /// Mark where `node` stands, a statement, a call, a `panic`, or a
    /// function's head, as the Rig place of the Zig written next, in the
    /// function being emitted (`placeSites`): a panic's frame in that Zig
    /// shows as the place, `file.rig:L:C in NAME` (`rig.writePanicTrace`).
    /// `leaveLine` ends it, the place it stands in going on after it. A
    /// `node` that starts where that place does needs no mark.
    fn enterLine(self: *Emitter, node: Sexp) Error!void {
        if (!self.places) return;
        const pos = self.facts.node(.startOf, node);
        if (self.line_marks.items.len > 0) {
            const outer = &self.line_marks.items[self.line_marks.items.len - 1];
            if (outer.pos == pos and outer.isIn(self.fun.name)) {
                outer.shared += 1;
                return;
            }
        }
        try self.beginPlace(pos);
    }

    /// End the place `enterLine` marked: the Zig after it is the place's
    /// it stood in, or, out of every one, has no Rig place.
    fn leaveLine(self: *Emitter) Error!void {
        if (!self.places) return;
        const inner = &self.line_marks.items[self.line_marks.items.len - 1];
        if (inner.shared > 0) {
            inner.shared -= 1;
            return;
        }
        self.endLine();
        try self.markOuter();
    }

    /// Mark `node`'s place, which the mark of another ends: `endLine`
    /// leaves it, and the next place's mark, or `markOuter`, follows.
    fn beginLine(self: *Emitter, node: Sexp) Error!void {
        if (self.places) try self.beginPlace(self.facts.node(.startOf, node));
    }

    fn beginPlace(self: *Emitter, pos: u32) Error!void {
        const p = try self.placeAt(pos);
        const same = if (self.line_marks.getLastOrNull()) |outer| outer.path.ptr == p.path.ptr and outer.isIn(p.fun) else false;
        try self.line_marks.append(self.allocator, p);
        try self.writeMark(&p, same);
    }

    fn endLine(self: *Emitter) void {
        if (!self.places) return;
        const inner = self.line_marks.pop().?;
        // What `markOuter` needs to know of the place it ends.
        self.left_outer = if (self.line_marks.getLastOrNull()) |outer| outer.path.ptr == inner.path.ptr and outer.isIn(inner.fun) else false;
    }

    /// Mark the place `endLine` went back to, or that there is none.
    fn markOuter(self: *Emitter) Error!void {
        if (!self.places) return;
        const n = self.line_marks.items.len;
        if (n == 0) return self.endPlaces();
        try self.writeMark(&self.line_marks.items[n - 1], self.left_outer);
    }

    /// Write the mark of `p`, without its file and function where they are
    /// those of the mark before it (`same`).
    fn writeMark(self: *Emitter, p: *const Place, same: bool) Error!void {
        try self.w.writeAll(&([1]u8{if (same) line_mark else named_mark} ++ p.at.bytes()));
        if (same) return;
        try self.w.writeAll(p.path);
        try self.w.writeAll(if (p.fun.len > 0) "\t in " else "\t");
        try self.w.writeAll(p.fun);
        try self.w.writeByte(named_mark);
    }

    /// Write the mark of Zig with no Rig place.
    fn endPlaces(self: *Emitter) Error!void {
        const none: MarkedPlace = .{};
        try self.w.writeAll(&([1]u8{line_mark} ++ none.bytes()));
    }

    /// Mark where `node` stands as a site of a failure's trace: the Zig
    /// written next, a `try` or a failing `return`, records its address
    /// in Zig's error return trace when a failure passes it, and the
    /// mark, `site_mark` around the place and the function it is in
    /// (`file.rig:L:C in parse`), says what that address shows as
    /// (`placeSites`).
    fn markSite(self: *Emitter, node: Sexp) Error!void {
        if (!self.places) return;
        const p = try self.placeAt(self.facts.node(.startOf, node));
        try self.w.writeByte(site_mark);
        try self.w.writeAll(p.path);
        try self.w.writeByte(':');
        try self.w.print("{d}:{d}", .{ p.at.line, p.at.col });
        if (p.fun.len > 0) try self.w.writeAll(" in ");
        try self.w.writeAll(p.fun);
        try self.w.writeByte(site_mark);
    }

    /// A Rig place: its file, the function it is in, or "", where it is in
    /// `source`, and its line and column in the file, the column counting
    /// runes from 1.
    const Place = struct {
        path: []const u8,
        fun: []const u8,
        pos: u32,
        at: MarkedPlace,
        /// How many places inside it start where it does (`enterLine`).
        shared: u32 = 0,

        /// Whether it is in function `fun`, as the emitter holds its name.
        fn isIn(p: Place, fun: []const u8) bool {
            return p.fun.ptr == fun.ptr and p.fun.len == fun.len;
        }
    };

    /// The place at `pos` of `source`, in the function being emitted.
    fn placeAt(self: *Emitter, pos: u32) Error!Place {
        const at = self.file.locate(pos);
        if (self.line_starts.items.len == 0) {
            try self.line_starts.append(self.allocator, 0);
            var i: usize = 0;
            while (std.mem.findScalarPos(u8, self.source, i, '\n')) |at_end| : (i = at_end + 1) try self.line_starts.append(self.allocator, @intCast(at_end + 1));
        }
        const starts = self.line_starts.items;
        const end: u32 = @intCast(@min(pos, self.source.len));
        // The line of the last place, the next one, or one searched for.
        var at_line = self.last_line;
        if (at_line + 1 < starts.len and starts[at_line + 1] <= end) at_line += 1;
        if (starts[at_line] > end or (at_line + 1 < starts.len and starts[at_line + 1] <= end)) at_line = std.sort.upperBound(u32, starts, end, orderU32) - 1;
        self.last_line = at_line;
        // The lines of the file `pos` is in count from its start.
        const first = if (at.start == 0) 0 else std.sort.upperBound(u32, starts, at.start, orderU32) - 1;
        var from: u32 = @max(starts[at_line], at.start);
        // A byte order mark at a file's start takes no column (`diag.lineCol`).
        if (from == at.start and std.mem.startsWith(u8, at.text, "\xEF\xBB\xBF") and end >= from + 3) from += 3;
        var col: u32 = 1;
        for (self.source[@min(from, end)..end]) |c| col += @intFromBool(c & 0xC0 != 0x80);
        return .{ .path = at.path, .fun = self.fun.name, .pos = pos, .at = .{ .line = @intCast(at_line - first + 1), .col = col } };
    }

    const closure_prefix = "a closure in ";

    fn orderU32(key: u32, item: u32) std.math.Order {
        return std.math.order(key, item);
    }

    /// Text `emitPrintArgs` puts among the values, each a Zig string
    /// literal: `start` before the first.
    const PrintText = struct { start: ?[]const u8 = null, sep: ?[]const u8 = null, end: ?[]const u8 = null };

    /// `print`'s text: a space between two values, and a newline.
    const print_text: PrintText = .{ .sep = "\" \"", .end = "\"\\n\"" };

    /// The tuple of pieces the runtime's writer reads: the values
    /// (`.{ a, &b }`), with `text.sep` between two and `text.end` after
    /// the last.
    fn emitPrintArgs(self: *Emitter, args: []const Sexp, text: PrintText) Error!void {
        try self.w.writeAll(".{");
        var n: usize = 0;
        if (text.start) |start| try self.emitPiece(&n, start);
        for (args, 0..) |a, i| {
            if (i > 0) if (text.sep) |sep| try self.emitPiece(&n, sep);
            // A template is its pieces, with nothing between them.
            if (a.isKind(.template)) {
                try self.emitTemplatePieces(&n, a);
                continue;
            }
            try self.emitPrintValue(&n, a);
        }
        if (text.end) |end| try self.emitPiece(&n, end);
        try self.w.writeAll(if (n > 0) " }" else "}");
    }

    /// One value of the tuple `emitPrintArgs` writes, after `n` others:
    /// a place by its address (`printsByAddress`), any other value bare.
    fn emitPrintValue(self: *Emitter, n: *usize, a: Sexp) Error!void {
        try self.w.writeAll(if (n.* == 0) " " else ", ");
        n.* += 1;
        try self.emitPrintOperand(a);
    }

    fn emitPrintOperand(self: *Emitter, a: Sexp) Error!void {
        if (try self.printsByAddress(a)) {
            const saved_read = self.read_place;
            defer self.read_place = saved_read;
            self.read_place = true;
            // `print(?x)` reads the place `print(x)` does.
            try self.emitAddressOf(if (a.isKind(.read)) ir.Read.operand(a) else a);
        } else try self.emitBare(a);
    }

    /// Template `t`'s pieces in the tuple `emitPrintArgs` writes: each
    /// piece of text that holds any as a Zig string literal, each slot's
    /// value as an argument's, and a show slot `{=e}` as its label
    /// (`e = `) and `rig.showSlot(v)`, which writes `v` as a part of another
    /// value is written.
    fn emitTemplatePieces(self: *Emitter, n: *usize, t: Sexp) Error!void {
        const count = facts.syntax.Template.slotCount(t);
        const block = facts.syntax.templateBlock(self.source, t);
        for (0..count + 1) |i| {
            var text: std.Io.Writer.Allocating = .init(self.arena.allocator());
            facts.syntax.writeTemplatePiece(&text.writer, self.source, t, block, i) catch return error.OutOfMemory;
            const body = text.written();
            if (body.len > 0) {
                try self.w.writeAll(if (n.* == 0) " " else ", ");
                n.* += 1;
                try writeTemplateText(self.w, body);
            }
            if (i == count) break;
            const slot = facts.syntax.Template.slot(t, i);
            const shown = facts.syntax.slotShown(slot);
            if (!slot.isKind(.spec) and !shown.isKind(.show)) {
                try self.emitPrintValue(n, slot);
                continue;
            }
            if (shown.isKind(.show)) {
                const label = try self.fmt("{s} = ", .{facts.syntax.showLabel(self.source, t, i)});
                try self.emitPiece(n, try self.fmt("\"{f}\"", .{std.zig.fmtString(label)}));
            }
            try self.w.writeAll(if (n.* == 0) " " else ", ");
            n.* += 1;
            if (slot.isKind(.spec)) try self.openSpecSlot(t, i);
            if (shown.isKind(.show)) {
                try self.w.writeAll(rt(.showSlot) ++ "(");
                try self.emitPrintOperand(ir.Show.value(shown));
                try self.w.writeAll(")");
            } else try self.emitPrintOperand(shown);
            if (slot.isKind(.spec)) try self.closeSpecSlot(t, i);
        }
    }

    /// `rig.specSlot(spec, ` before the value of slot `i` of template
    /// `t`, whose format spec (`FormatSpec`) the runtime reads as a
    /// constant: its fill, align, sign, zero padding, width and
    /// precision when written in digits, and type.
    fn openSpecSlot(self: *Emitter, t: Sexp, i: usize) Error!void {
        const text = facts.syntax.specText(self.source, t, i).?;
        const f = switch (facts.syntax.FormatSpec.read(text)) {
            .spec => |f| f,
            .bad => return self.unsupported(facts.syntax.Template.slot(t, i), "a format spec the checker rejects"),
        };
        try self.w.print(rt(.specSlot) ++ "(.{{ .fill = \"{f}\", .alignment = .{s}, .plus = {s}, .zero = {s}, .kind = .{s}", .{ std.zig.fmtString(f.fill), @tagName(f.alignment), if (f.plus) "true" else "false", if (f.zero) "true" else "false", @tagName(f.kind) });
        switch (f.width) {
            .none => {},
            .fixed => |w| try self.w.print(", .width = {d}", .{w}),
            .part => try self.w.writeAll(", .width_part = true"),
        }
        switch (f.precision) {
            .none => {},
            .fixed => |p| try self.w.print(", .precision = {d}", .{p}),
            .part => try self.w.writeAll(", .precision_part = true"),
        }
        try self.w.writeAll(" }, ");
    }

    /// The run-time width and precision of slot `i`'s format spec, `0`
    /// for each it does not take, after its value; what counts the
    /// characters of a value that is no number when the spec pads it
    /// (`std/char.zig`'s `char_count`, written into the package then);
    /// and the `)` that closes `rig.specSlot(`.
    fn closeSpecSlot(self: *Emitter, t: Sexp, i: usize) Error!void {
        const slot = facts.syntax.Template.slot(t, i);
        const text = facts.syntax.specText(self.source, t, i).?;
        const f = switch (facts.syntax.FormatSpec.read(text)) {
            .spec => |f| f,
            .bad => return self.unsupported(slot, "a format spec the checker rejects"),
        };
        const parts = ir.Spec.parts(slot);
        var k: usize = 0;
        for ([2]bool{ f.width == .part, f.precision == .part }) |taken| {
            try self.w.writeAll(", ");
            if (!taken) {
                try self.w.writeAll("0");
                continue;
            }
            try self.emitBare(parts[k]);
            k += 1;
        }
        const v = facts.syntax.Template.value(t, i);
        const numeric = if (self.typeOf(v)) |ty| self.facts.layout(.isNumeric, self.facts.layout(.unwrapViews, ty)) else false;
        if (f.width == .none or numeric) return self.w.writeAll(", null)");
        self.uses_chars = true;
        try self.w.writeAll(", __rig_chars.char_count)");
    }

    /// A piece of text in the tuple `emitPrintArgs` writes, after `n` others.
    fn emitPiece(self: *Emitter, n: *usize, literal: []const u8) Error!void {
        try self.w.writeAll(if (n.* == 0) " " else ", ");
        try self.w.writeAll(literal);
        n.* += 1;
    }

    /// Whether a `print`, `String(...)`, or `append` argument `a` reads a
    /// place that owns storage, or is viewed from one: a local, or a
    /// field or element of one (not a slice, which is a new value).
    fn printsByAddress(self: *Emitter, a: Sexp) Error!bool {
        return (try self.answers(a)).prints_by_address;
    }

    // =========================================================================
    // Closures
    // =========================================================================

    const Capture = struct {
        node: Sexp,
        mode: Tag,
        /// The capture's own symbol, seen inside the body.
        sym: SymbolId,
        name: []const u8,
        ty: TypeId,
        /// The captured binding, where the closure is created.
        outer: ?Local,
    };

    fn captureInfo(self: *Emitter, captures: Sexp) Error![]const Capture {
        var out: std.ArrayList(Capture) = .empty;
        for (facts.syntax.captureList(captures)) |cap| {
            const name_node = facts.syntax.captureNameNode(cap).?;
            const sym = self.facts.node(.symbolOf, name_node) orelse return self.unsupported(cap, "an unresolved capture");
            const s = self.facts.symbols.items[sym];
            const outer: ?Local = if (self.localBySym(s.origin)) |l| l.* else null;
            try out.append(self.arena.allocator(), .{ .node = cap, .mode = cap.kind().?, .sym = sym, .name = s.name, .ty = s.ty, .outer = outer });
        }
        return out.items;
    }

    /// `f = |captures| body` → a struct holding the captures with an
    /// `__rig_invoke` method; calls lower to `f.__rig_invoke(...)`. When a capture
    /// owns a resource, the closure is dropped at scope exit, which drops
    /// its fields.
    fn emitClosureBinding(self: *Emitter, name_node: Sexp, sym: SymbolId, lambda: Sexp) Error!void {
        var local: Local = .{ .sym = sym, .stack_closure = true };
        for (try self.captureInfo(ir.Lambda.captures(lambda))) |c| {
            if (self.holdOf(c.sym) != null) local.kind = .value;
        }
        if (local.kind != null) local.guard = self.resourceGuard(sym);
        const stored = try self.declare(local, self.srcText(name_node));
        _ = try self.emitStackClosure(stored.zig_name, lambda);
        if (stored.guard != .none) {
            try self.w.writeAll("\n");
            try self.writeIndent(self.indent);
            try self.emitGuard(stored);
        } else {
            try self.w.print(" _ = &{s};", .{stored.zig_name});
        }
    }

    /// `var name = struct { captures, fn __rig_invoke }{ inits };`. Returns
    /// whether a capture owns a resource.
    fn emitStackClosure(self: *Emitter, zig_name: []const u8, lambda: Sexp) Error!bool {
        const caps = try self.captureInfo(ir.Lambda.captures(lambda));
        try self.w.print("var {s} = ", .{zig_name});
        try self.emitClosureStruct(lambda, caps);
        try self.emitCaptureInit(caps);
        try self.w.writeAll(";");
        for (caps) |c| if (self.holdOf(c.sym) != null) return true;
        return false;
    }

    /// A closure's environment: its captures as fields and a `__rig_invoke`
    /// method taking its parameters.
    ///
    ///     struct { cap_x: T, pub fn __rig_invoke(__rig_self: *@This(), a: A) R { ... } }
    fn emitClosureStruct(self: *Emitter, lambda: Sexp, caps: []const Capture) Error!void {
        try self.expectWalked(lambda);
        const params = ir.Lambda.params(lambda);
        const ret = self.lambdaReturn(lambda);

        try self.w.writeAll("struct ");
        try self.openBrace();
        const env = if (self.closure_depth == 0) "__rig_self" else try self.fmt("__rig_self{d}", .{self.closure_depth});
        var uses_env = false;
        var once_caps: std.ArrayList(SymbolId) = .empty;
        for (caps) |c| {
            try self.writeIndent(self.indent);
            try self.w.print("{s}: ", .{try self.capField(c.name)});
            try self.emitTypeTy(c.ty);
            try self.w.writeAll(",\n");
            const field = try self.fmt("{s}.{s}", .{ env, try self.capField(c.name) });
            const kind = if (self.isPtrViewTy(c.ty)) null else self.holdOf(c.sym);
            if (kind != null and self.facts.layout(.isOnceCapture, c.sym)) {
                // A closure called once takes a capture it owns from its
                // environment into a binding of its body, which drops it
                // unless the body moves it out.
                _ = try self.declare(.{ .sym = c.sym, .ty = c.ty, .param_name = field, .kind = kind, .guard = self.resourceGuard(c.sym) }, c.name);
                try once_caps.append(self.arena.allocator(), c.sym);
                uses_env = true;
                continue;
            }
            uses_env = uses_env or self.facts.layout(.isUsed, c.sym);
            // Inside the body, a capture is a field of the environment.
            _ = try self.declare(.{ .sym = c.sym, .zig_name = field, .ty = c.ty }, c.name);
        }
        const once = self.facts.node(.isOnceClosure, lambda);
        if (once) try self.line("__rig_called: bool = false,", .{});
        try self.w.writeAll("\n");
        try self.writeIndent(self.indent);
        // A large frame is never inlined into its caller's.
        try self.w.print("pub {s}fn __rig_invoke({s}: *@This()", .{ if (self.facts.isLargeOwner(lambda)) "noinline " else "", env });
        self.closure_depth += 1;
        defer self.closure_depth -= 1;
        const saved_fun = self.fun;
        defer self.fun = saved_fun;
        // A closure's sites name the function it is written in.
        const in_name = if (std.mem.startsWith(u8, saved_fun.name, closure_prefix)) saved_fun.name else if (saved_fun.name.len > 0) try self.fmt(closure_prefix ++ "{s}", .{saved_fun.name}) else "a closure";
        self.fun = .{ .name = in_name, .return_ty = ret, .params = params, .unused_env = if (uses_env or once) "" else env, .once_caps = once_caps.items, .once_env = if (once) env else "" };
        try self.bindParams(params, false);
        for (params.items()) |p| {
            try self.w.writeAll(", ");
            try self.emitParam(p, false);
        }
        // A closure that may fail with fields takes the slot they go in.
        if (self.failsWithFields(ret)) {
            self.fun.has_out = true;
            self.fun.out_unmarked = true;
            self.fun.out_name = try self.fmt("__out_{d}", .{self.closure_depth});
            try self.w.print(", {s}: " ++ rt(.ErrSlot), .{self.fun.out_name});
        }
        try self.w.writeAll(") ");
        if (self.code_section) try self.w.writeAll("linksection(" ++ rt(.preempt_section) ++ ") ");
        if (ret) |r| try self.emitTypeTy(r) else try self.w.writeAll("void");
        try self.w.writeAll(" ");
        const body = ir.Lambda.body(lambda);
        try self.enterLine(lambda);
        if (self.facts.node(.lambdaYields, lambda)) try self.emitValueBody(body) else try self.emitBlock(body);
        try self.w.writeAll("\n");
        try self.closeBrace();
        try self.leaveLine();
    }

    /// The field of a closure's environment that holds capture `name`:
    /// `cap_x`. Self, `@`, is `cap_self`, so a capture named
    /// `self` is `cap_self'`, as `writeZigIdent` renames it.
    fn capField(self: *Emitter, name: []const u8) Error![]const u8 {
        if (std.mem.eql(u8, name, "@")) return "cap_self";
        if (std.mem.eql(u8, name, "self")) return "@\"cap_self'\"";
        // A field path, `p.a` or `@template`, is quoted whole.
        if (std.mem.indexOfAny(u8, name, ".@") != null) return self.fmt("@\"cap_{s}\"", .{name});
        return self.fmt("cap_{s}", .{name});
    }

    /// `{ .cap_x = init, ... }` evaluated where the closure is created.
    fn emitCaptureInit(self: *Emitter, caps: []const Capture) Error!void {
        if (caps.len == 0) return self.w.writeAll("{}");
        try self.w.writeAll("{");
        for (caps, 0..) |c, i| {
            try self.w.writeAll(if (i == 0) " " else ", ");
            try self.w.print(".{s} = ", .{try self.capField(c.name)});
            // A field path is the view its sigil makes there.
            const value = facts.syntax.captureValue(c.node);
            if (value != .nil) {
                try self.emitExpr(value);
                continue;
            }
            const outer = c.outer orelse return self.unsupported(c.node, "a capture of a name that is not a local");
            switch (c.mode) {
                .cap_clone => try self.writeCloneCapture(&outer, c.node, c.ty),
                .cap_weak => {
                    try self.writeLocalPlace(&outer);
                    try self.w.writeAll(".weakRef()");
                },
                .cap_move => if (outer.is_ptr and self.isPtrViewTy(c.ty)) {
                    // A moved pointer view moves the pointer.
                    try self.w.writeAll(outer.zig_name);
                } else try self.writeTake(&outer),
                .cap_read, .cap_write => try self.writeCapturedView(&outer, c.ty),
                else => try self.writeLocalPlace(&outer),
            }
        }
        try self.w.writeAll(" }");
    }

    /// `|+x|`: what `+x` gives of local `outer`, read through a view it
    /// holds (`sema.cloneable`): a handle counted again, an owner cloned
    /// part by part, or a copy of a value that copies.
    fn writeCloneCapture(self: *Emitter, outer: *const Local, node: Sexp, captured: TypeId) Error!void {
        const ty = outer.ty orelse return self.unsupported(node, "a capture of a value of unknown type");
        if (self.clonesThrough(ty, captured)) {
            try self.w.writeAll(rt(.cloneThrough) ++ "(");
            try self.emitTypeTy(captured);
            try self.w.writeAll(", ");
            try self.writeLocalPlace(outer);
            return self.w.writeAll(")");
        }
        switch (self.facts.layout(.cloneable, ty)) {
            .bump => switch (self.facts.types.get(self.peelViews(ty))) {
                .optional => {
                    try self.w.writeAll(rt(.cloneOptional) ++ "(");
                    try self.writeLocalPlace(outer);
                    try self.w.writeAll(")");
                },
                .shared => {
                    try self.writeLocalPlace(outer);
                    try self.w.writeAll(".cloneStrong()");
                },
                else => {
                    try self.writeLocalPlace(outer);
                    try self.w.writeAll(".cloneWeak()");
                },
            },
            .text, .deep => if (self.facts.layout(.unwrapViews, ty) == self.facts.types.string_view_id) {
                try self.w.writeAll(rt(.String) ++ ".of(.{ ");
                try self.writeLocalPlace(outer);
                try self.w.writeAll(" })");
            } else {
                try self.w.writeAll(rt(.cloneValue) ++ "(&(");
                try self.writeLocalPlace(outer);
                try self.w.writeAll("))");
            },
            // A generic `T` as each instance clones it (`rig.cloneAs`).
            .depends => {
                try self.w.writeAll(rt(.cloneAs) ++ "(");
                try self.emitTypeTy(self.facts.layout(.unwrapViews, ty));
                try self.w.writeAll(", ");
                try self.writeLocalPlace(outer);
                try self.w.writeAll(")");
            },
            .copy => try self.writeLocalPlace(outer),
            .no => return self.unsupported(node, "a clone of a value that moves"),
        }
    }

    /// `|?x|` / `|!x|`: the view of local `outer` a closure holds, of
    /// type `ty`, as `?x` / `!x` gives it: a pointer, or for a read
    /// view of plain data, the value.
    fn writeCapturedView(self: *Emitter, outer: *const Local, ty: TypeId) Error!void {
        // `|?f|` of a stack closure views its environment.
        if (outer.stack_closure) if (self.facts.layout(.callableFn, ty)) |f| {
            try self.emitCallableTy(.FnRef, f);
            return self.w.print(".of(@TypeOf({s}), &{s})", .{ outer.zig_name, outer.zig_name });
        };
        // A read view of a String is its bytes.
        if (outer.ty) |t| if (self.facts.layout(.viewsStringBytes, .{ self.facts.layout(.unwrapViews, t), ty })) {
            try self.writeLocalPlace(outer);
            return self.w.writeAll(".bytes()");
        };
        const outer_is_view = if (outer.ty) |t| switch (self.facts.types.get(t)) {
            .read_view, .write_view => true,
            else => false,
        } else false;
        // `|?w|` of a `!{Shape}` holds the read view it gives, a value of
        // another Zig type (`rig.ApiView`).
        if (outer.ty) |t| if (self.facts.types.get(t) == .write_view and self.facts.objectView(t) != null and self.facts.types.get(ty) == .read_view) {
            try self.writeLocalPlace(outer);
            return self.w.writeAll(".read()");
        };
        // A read view, in a generic body, of what a write view points
        // at is that value's own read view (`rig.readView`).
        const outer_writes = if (outer.ty) |t| self.facts.types.get(t) == .write_view else false;
        if (outer_writes and self.facts.layout(.writeSliceElem, ty) == null and self.genericReadView(ty) != null) {
            return self.w.print(rt(.readView) ++ "({s})", .{outer.zig_name});
        }
        // A `![]T` is the slice itself; a view of a view passes it on.
        if (self.facts.layout(.writeSliceElem, ty) != null or (outer_is_view and (self.isPtrViewTy(ty) or !outer.is_ptr))) {
            return self.w.writeAll(outer.zig_name);
        }
        if (self.genericReadView(ty) != null) {
            try self.w.writeAll(rt(.readView) ++ "(");
            if (!outer.is_ptr) try self.w.writeAll("&");
            try self.w.writeAll(outer.zig_name);
            return self.w.writeAll(")");
        }
        if (self.isPtrViewTy(ty)) {
            if (!outer.is_ptr) try self.w.writeAll("&");
            return self.w.writeAll(outer.zig_name);
        }
        try self.writeLocalPlace(outer);
    }

    /// `*|captures, params| body` → a heap-allocated environment, erased
    /// into the runtime closure and boxed:
    ///
    ///     __rig_closure_N: {
    ///         const __rig_Env_N = struct { cap_x: T, pub fn __rig_invoke(...) R { ... } };
    ///         const __rig_env_N = rig.create(__rig_Env_N);
    ///         __rig_env_N.* = .{ .cap_x = ... };
    ///         break :__rig_closure_N rig.shared(rig.Closure(&.{ A }, R).init(__rig_Env_N, __rig_env_N));
    ///     }
    ///
    /// The environment is freed when the last strong handle drops.
    fn emitOwnedClosure(self: *Emitter, lambda: Sexp) Error!void {
        const f = self.facts.layout(.fnType, self.typeOf(lambda)) orelse return self.unsupported(lambda, "an untyped closure");
        const caps = try self.captureInfo(ir.Lambda.captures(lambda));
        const id = self.nextId();
        const env = try self.fmt("__rig_Env_{d}", .{id});
        const env_ptr = try self.hiddenStorage(lambda, .closure_env, .owned, .{ .id = id });

        try self.w.print("__rig_closure_{d}: ", .{id});
        try self.openBrace();
        try self.writeIndent(self.indent);
        try self.w.print("const {s} = ", .{env});
        try self.emitClosureStruct(lambda, caps);
        try self.w.writeAll(";\n");
        try self.line("const {s} = " ++ rt(.create) ++ "({s});", .{ env_ptr, env });
        try self.writeIndent(self.indent);
        try self.w.print("{s}.* = .", .{env_ptr});
        try self.emitCaptureInit(caps);
        try self.w.writeAll(";\n");
        try self.writeIndent(self.indent);
        try self.w.print("break :__rig_closure_{d} " ++ rt(.shared) ++ "(", .{id});
        try self.emitCallableTy(.Closure, f);
        try self.w.print(".init({s}, {s}));\n", .{ env, env_ptr });
        try self.closeBrace();
    }

    /// The runtime type behind a function type: `rig.Closure(&.{ A, B }, R)`
    /// for an owned closure `*fun(A, B) -> R`, `rig.FnRef(...)` for a
    /// callable view `?fun(A, B) -> R`.
    fn emitCallableTy(self: *Emitter, comptime runtime_type: runtime_names.Name, f: facts.FunctionType) Error!void {
        try self.w.writeAll(rt(runtime_type) ++ "(&.{");
        for (f.params, 0..) |p, i| {
            try self.w.writeAll(if (i == 0) " " else ", ");
            try self.emitTypeTy(p);
        }
        // A function that may fail with fields takes the slot they go in,
        // last, as a declared one does. A callable view of any fallible
        // function takes it, whatever its set: `FnRef` drops it for a
        // function that takes none, and a view typed `!E`, a set
        // parameter, is one type in every instance.
        const out = if (runtime_type == .FnRef)
            self.facts.types.get(f.returns) == .fallible
        else
            self.failsWithFields(f.returns);
        if (out) try self.w.writeAll(if (f.params.len > 0) ", " ++ rt(.ErrSlot) else " " ++ rt(.ErrSlot));
        try self.w.writeAll(if (f.params.len > 0 or out) " }, " else "}, ");
        if (f.is_sub and f.returns == self.facts.types.void_id) try self.w.writeAll("void") else try self.emitTypeTy(f.returns);
        try self.w.writeAll(")");
    }

    /// `?{Shape}` or `!{Shape}`: `rig.ApiView(__rig_table_Shape, .read)`,
    /// or `.write`.
    fn emitObjectViewTy(self: *Emitter, ty: TypeId, o: facts.ApiObject) Error!void {
        try self.w.writeAll(rt(.ApiView) ++ "(");
        try self.writeTableName(o.api);
        try self.w.writeAll(if (self.facts.types.get(ty) == .write_view) ", .write, " else ", .read, ");
        try self.writeObjectBuiltins(o);
        try self.w.writeAll(")");
    }

    /// The built-in APIs an object's braces name after its API, as they
    /// spell them: `" + Owned + Print"`, or `""`.
    fn writeObjectBuiltins(self: *Emitter, o: facts.ApiObject) Error!void {
        try self.w.writeAll("\"");
        var it = o.builtins.iterator();
        while (it.next()) |b| try self.w.print(" + {s}", .{@tagName(b)});
        try self.w.writeAll("\"");
    }

    /// `e`, viewed where a callable view of function type `fn_ty` is
    /// expected (`SemContext.callableOf`): a function, as
    /// `rig.FnRef(...).ofFn(f)`, or a viewed owned closure, as
    /// `.ofClosure(handle)`. A closure literal was hoisted
    /// (`hoistClosure`).
    fn emitViewedCallable(self: *Emitter, e: Sexp, fn_ty: TypeId) Error!void {
        const f = self.facts.types.get(fn_ty).function;
        try self.emitCallableTy(.FnRef, f);
        const ty = self.typeOf(e) orelse return self.unsupported(e, "an untyped callable");
        try self.w.writeAll(if (self.facts.layout(.ownedClosureFn, ty) != null) ".ofClosure(" else ".ofFn(");
        const saved = self.making(e, .view);
        defer self.coercing = saved;
        try self.emitExpr(e);
        try self.w.writeAll(")");
    }

    /// `?f` where `f` is a stack closure, a function value, or already a
    /// callable view: the `rig.FnRef` of function type `fn_ty`.
    fn emitFnRef(self: *Emitter, operand: Sexp, fn_ty: TypeId) Error!void {
        const ty = self.typeOf(operand) orelse return self.unsupported(operand, "an untyped callable");
        if (self.facts.layout(.callableFn, ty) != null) return self.emitExpr(operand);
        const f = self.facts.types.get(fn_ty).function;
        if (operand == .src) if (self.localOf(operand)) |local| if (local.stack_closure) {
            try self.emitCallableTy(.FnRef, f);
            return self.w.print(".of(@TypeOf({s}), &{s})", .{ local.zig_name, local.zig_name });
        };
        try self.emitCallableTy(.FnRef, f);
        try self.w.writeAll(".ofFn(");
        try self.emitExpr(operand);
        try self.w.writeAll(")");
    }

    /// A closure literal passed to the call being hoisted as a viewed
    /// callable: its environment `__rig_env_N`, dropped when the call's
    /// block ends if it owns what it captured, and the `rig.FnRef`
    /// viewing it, the argument `h.name`.
    fn hoistClosure(self: *Emitter, h: Hoisted, fn_ty: TypeId) Error!void {
        const env = try self.hiddenStorage(h.node, .environment, .owned, .next);
        try self.writeIndent(self.indent);
        const owns = try self.emitStackClosure(env, h.node);
        try self.w.writeAll("\n");
        try self.poisonAtExit(env);
        // A closure called at most once takes what it owns of its
        // environment when it is called, and drops it there; otherwise
        // the environment drops it.
        if (owns) {
            if (self.facts.node(.isOnceClosure, h.node)) {
                try self.line("defer if (!{s}.__rig_called) " ++ rt(.dropFields) ++ "(&{s});", .{ env, env });
            } else try self.line("defer " ++ rt(.dropFields) ++ "(&{s});", .{env});
        }
        try self.writeIndent(self.indent);
        try self.w.print("const {s} = ", .{h.name});
        try self.emitCallableTy(.FnRef, self.facts.types.get(fn_ty).function);
        try self.w.print(".of(@TypeOf({s}), &{s});\n", .{ env, env });
        try self.hoisted.append(self.allocator, .{ .node = h.node, .name = h.name });
    }

    /// The value type a closure literal's body produces, or null.
    fn lambdaReturn(self: *Emitter, lambda: Sexp) ?TypeId {
        const f = self.facts.layout(.fnType, self.typeOf(lambda)) orelse return null;
        return switch (self.facts.types.get(f.returns)) {
            .void, .unknown, .invalid, .noreturn => null,
            else => f.returns,
        };
    }

    // =========================================================================
    // Types
    // =========================================================================

    /// A type sema resolved.
    fn emitTypeTy(self: *Emitter, ty: TypeId) Error!void {
        const ctx = self.facts;
        // An error that carries fields is a `rig.ErrorValue`.
        if (!self.error_codes and self.isErrorValueTy(ty)) return self.w.writeAll(rt(.ErrorValue));
        switch (ctx.types.get(ty)) {
            .void, .any_error, .bool, .string_view, .static, .string, .symbol, .int_literal, .float_literal, .int, .float => try self.emitBuiltinTy(ctx.types.get(ty)),
            .optional => |inner| {
                if (self.routesPayload(inner)) {
                    try self.w.writeAll(rt(.Opt) ++ "(");
                    try self.emitTypeTy(inner);
                    return self.w.writeAll(")");
                }
                try self.w.writeAll("?");
                try self.emitTypeTy(inner);
            },
            // `T!` is any error; `T!E` the Zig set `E` names.
            .fallible => |f| {
                if (f.set == self.facts.types.any_error_id) try self.w.writeAll("anyerror!") else {
                    const saved = self.error_codes;
                    self.error_codes = true;
                    defer self.error_codes = saved;
                    try self.emitTypeTy(f.set);
                    try self.w.writeAll("!");
                }
                try self.emitTypeTy(f.ok);
            },
            .read_view => |inner| {
                if (ctx.layout(.callableFn, ty)) |f| return self.emitCallableTy(.FnRef, f);
                if (ctx.objectView(ty)) |o| return self.emitObjectViewTy(ty, o);
                if (self.genericReadView(ty) != null) {
                    try self.w.writeAll(rt(.ReadView) ++ "(");
                    try self.emitTypeTy(inner);
                    return self.w.writeAll(")");
                }
                if (self.readViewIsPtr(inner)) return self.emitViewPtrTy(inner, .read);
                try self.emitTypeTy(inner);
            },
            .write_view => |inner| {
                if (ctx.objectView(ty)) |o| return self.emitObjectViewTy(ty, o);
                // A `![]T` is the Zig slice itself, writable.
                if (ctx.layout(.writeSliceElem, ty)) |elem| {
                    try self.w.writeAll("[]");
                    return self.emitTypeTy(elem);
                }
                // A 64-bit word is held at four-byte alignment in records,
                // optionals, and tables (`rig.wordAlign`), so a write view
                // of one points at that alignment; one of a type parameter
                // at its argument's (`rig.WritePtr`).
                if (ctx.types.get(inner) == .type_var) {
                    try self.w.writeAll(rt(.WritePtr) ++ "(");
                    try self.emitTypeTy(inner);
                    return self.w.writeAll(")");
                }
                try self.w.writeAll(if (self.facts.wordAlignedField(inner)) "*align(4) " else "*");
                try self.emitTypeTy(inner);
            },
            .shared, .weak => |inner| {
                // `*{Shape}` and `~{Shape}`: `rig.ApiShared(__rig_table_Shape,
                // "")`, `rig.ApiWeak(...)`.
                if (ctx.objectHandle(ty)) |o| {
                    try self.w.writeAll(if (ctx.types.get(ty) == .shared) rt(.ApiShared) ++ "(" else rt(.ApiWeak) ++ "(");
                    try self.writeTableName(o.api);
                    try self.w.writeAll(", ");
                    try self.writeObjectBuiltins(o);
                    return self.w.writeAll(")");
                }
                // `*Frozen[T]`: a `T` behind a handle counted atomically.
                if (ctx.layout(.frozenValue, inner)) |value| {
                    try self.w.writeAll("*" ++ rt(.Frozen) ++ "(");
                    try self.emitTypeTy(value);
                    return self.w.writeAll(")");
                }
                try self.w.writeAll(if (ctx.types.get(ty) == .shared) "*" ++ rt(.Shared) ++ "(" else rt(.Weak) ++ "(");
                switch (ctx.types.get(inner)) {
                    .function => |f| try self.emitCallableTy(.Closure, f),
                    else => try self.emitTypeTy(inner),
                }
                try self.w.writeAll(")");
            },
            .slice => |s| {
                try self.w.writeAll("[]const ");
                try self.emitTypeTy(s.elem);
            },
            .array => |a| {
                try self.w.writeAll("[");
                try self.emitTypeTy(a.len);
                try self.w.writeAll("]");
                try self.emitTypeTy(a.elem);
            },
            .simd => |v| {
                if (v.elem == self.facts.types.bool_id) {
                    try self.w.writeAll(rt(.Mask) ++ "(");
                    try self.emitTypeTy(v.len);
                    return self.w.writeAll(")");
                }
                try self.w.writeAll("@Vector(");
                try self.emitTypeTy(v.len);
                try self.w.writeAll(", ");
                try self.emitTypeTy(v.elem);
                try self.w.writeAll(")");
            },
            // `Slot[n]`: the runtime's smallest unsigned that holds `n - 1`.
            .slot => |n| {
                try self.w.writeAll(rt(.SlotOf) ++ "(");
                try self.emitTypeTy(n);
                try self.w.writeAll(")");
            },
            // An array length or a generic type's value argument.
            .ct_value => |v| try self.w.print("{d}", .{v.int}),
            .ct_param => |sym_id| try self.writeTypeParam(sym_id.sym),
            .nominal => |in| if (ctx.layout(.owns, in)) try self.writeNominalName(in.sym) else {
                const foreign = ctx.foreign(in.module_id) orelse return self.unsupported(.nil, "a type from an unloaded module");
                try self.writeModuleRef(in.module_id);
                try self.w.print(".{f}", .{ident(foreign.symbols.items[in.sym].name)});
            },
            .parameterized_nominal => |pn| {
                if (self.isSelfInstance(pn)) return self.w.writeAll("__rig_Self");
                // `^{Shape}`: `rig.ApiBox(__rig_table_Shape)`.
                if (pn.sym == ctx.builtins.box) if (ctx.objectBox(ty)) |o| {
                    try self.w.writeAll(rt(.ApiBox) ++ "(");
                    try self.writeTableName(o.api);
                    try self.w.writeAll(", ");
                    try self.writeObjectBuiltins(o);
                    return self.w.writeAll(")");
                };
                if (pn.inline_len > 0) {
                    // `List[T, inline: n]`.
                    try self.w.writeAll(rt(.InlineList) ++ "(");
                    try self.emitTypeList(pn.args);
                    return self.w.print(", {d})", .{pn.inline_len});
                }
                const home = if (ctx.layout(.owns, pn.sym)) ctx else ctx.foreign(pn.sym.module_id) orelse return self.unsupported(.nil, "a type from an unloaded module");
                if (ctx.layout(.owns, pn.sym)) try self.writeNominalName(pn.sym.sym) else {
                    try self.writeModuleRef(pn.sym.module_id);
                    try self.w.print(".{f}", .{ident(home.symbols.items[pn.sym.sym].name)});
                }
                try self.w.writeAll("(");
                try self.emitTypeArgs(ty, home.takesWitnesses(pn.sym.sym), pn.args);
                try self.w.writeAll(")");
            },
            // A generic function's type parameter is its `comptime`
            // parameter; a generic type's, its function's.
            .type_var => |sym_id| try self.writeTypeParam(sym_id.sym),
            .function => |f| {
                try self.w.writeAll("*const fn (");
                try self.emitTypeList(f.params);
                // A function that may fail with fields takes the slot they
                // go in, last (`emitCallableTy`).
                if (self.failsWithFields(f.returns)) try self.w.writeAll(if (f.params.len > 0) ", " ++ rt(.ErrSlot) else rt(.ErrSlot));
                try self.w.writeAll(") ");
                try self.emitTypeTy(f.returns);
            },
            // Several results: a tuple of them, given by `return .{ a, b }`.
            .results => |parts| {
                try self.w.writeAll("@Tuple(&.{ ");
                try self.emitTypeList(parts);
                try self.w.writeAll(" })");
            },
            else => return self.unsupported(.nil, "a value of this type"),
        }
    }

    /// A built-in type, which needs no type store.
    fn emitBuiltinTy(self: *Emitter, t: facts.Type) Error!void {
        switch (t) {
            .void => try self.w.writeAll("void"),
            .any_error => try self.w.writeAll("anyerror"),
            .bool => try self.w.writeAll("bool"),
            .string_view, .static => try self.w.writeAll("[]const u8"),
            .string => try self.w.writeAll(rt(.String)),
            .symbol => {
                self.uses_symbols = true;
                try self.w.writeAll("__rig_sym.Symbol");
            },
            .int_literal => try self.w.writeAll(int_zig),
            .float_literal => try self.w.writeAll(float_zig),
            .int => |i| if (i.bits == 0) try self.w.writeAll(int_zig) else try self.w.print("{c}{d}", .{ @as(u8, if (i.signed) 'i' else 'u'), i.bits }),
            .float => |f| if (f.bits == 0) try self.w.writeAll(float_zig) else try self.w.print("f{d}", .{f.bits}),
            else => return self.unsupported(.nil, "a value of this type"),
        }
    }

    /// A type parameter, or a compile-time value parameter: a generic
    /// function's `comptime` parameter, or a generic type's function's.
    fn writeTypeParam(self: *Emitter, sym: SymbolId) Error!void {
        // An associated type is named through its base: by the witness of
        // the bound that declares it (`W_S_Source.@"Source.Item"`), or, for an
        // iterator's item, by what its `next` gives (`rig.IterItem(I)`).
        if (self.facts.symbols.items[sym].assoc_of) |of| switch (of.api) {
            .user => |u| return self.w.print("{s}.{f}", .{ try self.witnessParamName(of.base, u.api), ident(try self.facts.layout(.apiMember, .{ self.arena.allocator(), u.api, of.name })) }),
            .iter => {
                try self.w.writeAll(rt(.IterItem) ++ "(");
                try self.writeTypeParam(of.base);
                return self.w.writeAll(")");
            },
        };
        if (self.localBySym(sym)) |local| return self.w.writeAll(local.zig_name);
        try self.w.print("{f}", .{ident(self.facts.symbols.items[sym].name)});
    }

    /// `A, B, C`.
    fn emitTypeList(self: *Emitter, tys: []const TypeId) Error!void {
        for (tys, 0..) |t, i| {
            if (i > 0) try self.w.writeAll(", ");
            try self.emitTypeTy(t);
        }
    }

    /// A user nominal, or a runtime one (`List` → `rig.List`).
    fn writeNominalName(self: *Emitter, sym: SymbolId) Error!void {
        const s = self.facts.symbols.items[sym];
        // The value of `task.select(name: arm, ...)`: one Zig type per
        // list of names and payloads (`rig.Select`).
        if (s.flags.select_result) {
            try self.w.writeAll(rt(.Select) ++ "(&.{ ");
            for (s.fields.?, 0..) |f, i| try self.w.print("{s}\"{s}\"", .{ if (i > 0) ", " else "", f.name });
            try self.w.writeAll(" }, &.{ ");
            for (s.fields.?, 0..) |f, i| {
                if (i > 0) try self.w.writeAll(", ");
                if (f.payload) |p| try self.emitTypeTy(p[0].ty) else try self.w.writeAll("void");
            }
            return self.w.writeAll(" })");
        }
        if (self.facts.isBuiltinGeneric(sym) or self.facts.isBuiltinEnum(sym) or self.facts.refOf(sym) == self.facts.builtins.printer or self.facts.refOf(sym) == self.facts.builtins.hasher) {
            // The runtime's `Box(T)` is `^T`.
            if (self.facts.refOf(sym) == self.facts.builtins.box) return self.w.writeAll(rt(.Box));
            return self.w.print("rig.{s}", .{s.name});
        }
        try self.writeModuleName(s.name);
    }

    /// Another module, by the name this one imports it as, or, for a
    /// module reached only through an import, by its file.
    fn writeModuleRef(self: *Emitter, module_id: u32) Error!void {
        for (0..self.facts.importCount()) |i| {
            const imp = self.facts.importAt(i);
            if (imp.module_id == module_id) return self.writeModuleZig(module_id);
        }
        const foreign = self.facts.foreign(module_id) orelse return self.unsupported(.nil, "a type from an unloaded module");
        try self.w.print("@import(\"{s}\")", .{foreign.zig_file});
    }

    /// The generic type being emitted, applied to its own parameters:
    /// `__rig_Self` inside its body.
    fn isSelfInstance(self: *Emitter, pn: facts.ParamNominal) bool {
        const n = self.nominal orelse return false;
        if (pn.sym != self.facts.refOf(n.sym)) return false;
        const params = self.facts.symbols.items[n.sym].type_params orelse return false;
        if (params.len != pn.args.len) return false;
        for (params, pn.args) |p, a| switch (self.facts.types.get(a)) {
            .type_var, .ct_param => |v| if (v != self.facts.refOf(p)) return false,
            else => return false,
        };
        return true;
    }

    // -------------------------------------------------------------------------
    // Type queries (all from sema's facts)
    // -------------------------------------------------------------------------

    /// Whether `e` names a variant as `K.name` or `m.K.name`: a member
    /// whose object is a type, by name or through a module, which has no
    /// value's type (`check/expr.zig`, `namesVariantOf`).
    fn namesVariant(self: *Emitter, e: Sexp) bool {
        if (!e.isKind(.member)) return false;
        return self.typeOf(ir.Member.object(e)) == null;
    }

    /// `e`, or, where `e` is the projection's `?` of a place written
    /// bare (`SemContext.isProjected`), that place: read in place, by a clone,
    /// a comparison, or as the self of `order` or `hash`, it makes the code
    /// the place does. The inlining count walks the same contexts as the
    /// place (`accounts.zig`: `takesInPlace`, a `match` subject, a method's
    /// self), and those where emit makes the place's code by another path
    /// (`as`, a template, print and String calls); `tools/emit-equal`
    /// holds both to the rule-off Zig and frame accounts.
    fn seeProjected(self: *Emitter, e: Sexp) Sexp {
        return if (e.isKind(.read) and self.facts.node(.isProjected, e)) ir.Read.operand(e) else e;
    }

    /// The String place a written `?` reads (`?r.name`, `?f(r).name`,
    /// `?xs[0]`), which a clone copies as the place itself, as it does the
    /// projection's `?` (`seeProjected`), so written and implied `?` make one
    /// code; any other operand as it is. Not a call's result, which its
    /// statement holds in a slot of its own (`?mk()`).
    fn clonedPlace(self: *Emitter, e: Sexp) Sexp {
        if (!e.isKind(.read)) return e;
        const place = ir.Read.operand(e);
        if (!(place.isKind(.member) or place.isKind(.index) or place == .src)) return e;
        const ty = self.typeOf(place) orelse return e;
        return if (ty == self.facts.types.string_id) place else e;
    }

    /// The type sema recorded for an expression. Poison types count as
    /// unknown.
    fn typeOf(self: *Emitter, expr: Sexp) ?TypeId {
        const ty = self.facts.node(.typeOf, expr) orelse return null;
        return self.known(ty);
    }

    fn symType(self: *Emitter, sym: SymbolId) ?TypeId {
        return self.known(self.facts.symbols.items[sym].ty);
    }

    fn known(self: *Emitter, ty: TypeId) ?TypeId {
        if (ty == self.facts.types.unknown_id or ty == self.facts.types.invalid_id) return null;
        return ty;
    }

    /// Whether `+x` of a `ty` giving an `out` clones through an optional
    /// of a view: `out` is the optional of a clone of what it reaches
    /// (`sema.clonedThrough`, `R?` of a `(?R)?`).
    fn clonesThrough(self: *Emitter, ty: TypeId, out: TypeId) bool {
        return out != self.peelViews(ty) and self.facts.types.get(out) == .optional;
    }

    /// `+x` of an optional of a view, `operand`, as the owned optional
    /// `out` it gives (`rig.cloneThrough`).
    fn writeCloneThrough(self: *Emitter, out: TypeId, operand: Sexp) Error!void {
        try self.w.writeAll(rt(.cloneThrough) ++ "(");
        try self.emitTypeTy(out);
        try self.w.writeAll(", ");
        try self.emitBare(operand);
        try self.w.writeAll(")");
    }

    fn peelViews(self: *Emitter, ty: TypeId) TypeId {
        return self.facts.layout(.unwrapViews, ty);
    }

    /// `lower.variantPayload`.
    fn variantPayload(self: *Emitter, enum_ty: TypeId, vname: []const u8) ?[]const facts.Field {
        return self.facts.layout(.variantPayload, .{ enum_ty, vname });
    }

    /// How binding `sym` holds its value (its var's `drop`, which
    /// lowering makes), or null for one that owns nothing to drop. A
    /// binding that holds one gets `var` storage and a drop guard, owned
    /// `as` and payload bindings, and an owned closure environment; the
    /// kind picks its drop call.
    fn holdOf(self: *Emitter, sym: SymbolId) ?ResourceKind {
        return (self.lowered.?.bindingOf(sym) orelse return null).drop;
    }

    /// How the var of `kind` that holds the value of `e`, or a discard of
    /// it, drops it (`Var.drop`), or null when it owns nothing.
    fn dropOf(self: *Emitter, e: Sexp, kind: facts.StorageKind) Error!?ResourceKind {
        return (try self.needVar(e, kind)).drop;
    }

    /// Whether the task `call` makes stays in its maker's frame and is
    /// waited for there, a fork (`StorageKind.task_record`).
    fn taskInFrame(self: *Emitter, call: Sexp) bool {
        return self.varOf(call, .task_record) != null;
    }

    /// The hidden var of `kind` lowering made for `node`.
    fn varOf(self: *Emitter, node: Sexp, kind: facts.StorageKind) ?*const facts.lir.Var {
        return self.lowered.?.varOf(node, kind);
    }

    /// The var of `kind` lowering made for `node`: one it did not make is
    /// storage the ownership checker did not walk, an internal error.
    fn needVar(self: *Emitter, node: Sexp, kind: facts.StorageKind) Error!*const facts.lir.Var {
        return self.varOf(node, kind) orelse self.unsupported(node, "hidden storage no body's lowering made");
    }

    fn isBuiltinInstance(self: *Emitter, ty: TypeId, sym_id: facts.SymbolRef) bool {
        return switch (self.facts.types.get(self.peelViews(ty))) {
            .parameterized_nominal => |pn| pn.sym == sym_id,
            else => false,
        };
    }

    /// A Cell holding a List, reached by value, view, or shared handle.
    fn isCellListTy(self: *Emitter, ty: TypeId) bool {
        const cell = switch (self.facts.types.get(self.facts.layout(.unwrapReadAccess, ty))) {
            .parameterized_nominal => |pn| if (pn.sym == self.facts.builtins.cell and pn.args.len == 1) pn.args[0] else return false,
            else => return false,
        };
        return self.isListTy(cell);
    }

    fn isListTy(self: *Emitter, ty: TypeId) bool {
        return self.isBuiltinInstance(ty, self.facts.builtins.list);
    }

    /// Whether a value of `ty` is a shared handle, or a view of one: a
    /// pointer to it is a pointer to a pointer, which Zig does not reach
    /// a field or method through.
    fn reachesHandle(self: *Emitter, ty: ?TypeId) bool {
        return self.facts.types.get(self.peelViews(ty orelse return false)) == .shared;
    }

    /// `.*` for each pointer a value of `ty`, a shared handle or a view
    /// of one, is above the handle: Zig reaches a field through a
    /// pointer to the handle's box, never through one to the handle.
    fn derefToHandle(self: *Emitter, ty: ?TypeId) Error!void {
        if (self.reachesHandle(ty)) try self.w.writeAll(try self.viewDerefs(ty.?));
    }

    /// `.*` for each view of `ty` held as a pointer: what reaches the
    /// value a `ty` views, which Zig compares with no pointer to it.
    fn viewDerefs(self: *Emitter, ty: TypeId) Error![]const u8 {
        var derefs: []const u8 = "";
        var t = ty;
        while (true) switch (self.facts.types.get(t)) {
            .read_view, .write_view => |inner| {
                if (self.isPtrViewTy(t)) derefs = try self.fmt("{s}.*", .{derefs});
                t = inner;
            },
            else => return derefs,
        };
    }

    /// The element a `for` over a value of `ty` walks: a List's, an
    /// array's, or a slice's, through views; null for any other.
    fn loopElem(self: *Emitter, ty: TypeId) ?TypeId {
        const t = self.peelViews(ty);
        return switch (self.facts.types.get(t)) {
            .array => |a| a.elem,
            .slice => |sl| sl.elem,
            .parameterized_nominal => |pn| if (self.isListTy(t) or self.facts.layout(.tableElem, t) != null) pn.args[0] else null,
            else => null,
        };
    }

    fn isStructLike(self: *Emitter, ty: TypeId) bool {
        return switch (self.facts.types.get(self.peelViews(ty))) {
            .nominal, .parameterized_nominal => true,
            else => false,
        };
    }

    /// Whether member access on `ty` reaches, through shared handles
    /// (`*T`, `*Frozen[T]`) and boxes, a value `hasLen` holds of: its
    /// `.len` is read there (`writeReach`).
    fn hasLenReached(self: *Emitter, ty: TypeId) bool {
        return self.hasLen(self.facts.layout(.unwrapAccess, ty));
    }

    fn hasLen(self: *Emitter, ty: TypeId) bool {
        const peeled = self.peelViews(ty);
        return switch (self.facts.types.get(peeled)) {
            .array, .slice, .string_view, .static => true,
            else => self.isListTy(peeled) or self.facts.layout(.tableElem, peeled) != null,
        };
    }

    /// Numbers, Bool, `?String`, functions, and optionals of them: bindings
    /// of these types are annotated, since a literal or branch value alone
    /// has no runtime type, and a function name alone is a function body,
    /// not a pointer to one.
    fn isPlainTy(self: *Emitter, ty: TypeId) bool {
        return switch (self.facts.types.get(ty)) {
            .int, .float, .int_literal, .float_literal, .bool, .string_view, .static, .function, .slot => true,
            .optional => |inner| self.isPlainTy(inner),
            else => false,
        };
    }

    /// An error set (local or imported) or any error: its members are
    /// spelled `error.name`.
    fn isErrorSetTy(self: *Emitter, ty: TypeId) bool {
        const t = self.peelViews(ty);
        return self.facts.types.get(t) == .any_error or self.facts.layout(.isErrorSet, t) or self.facts.layout(.isSetParam, t);
    }

    /// The type an integer literal takes in arithmetic of `e`'s type: a
    /// float type (a `Float` literal is a `Float`) or a type parameter.
    fn literalTypeOf(self: *Emitter, e: Sexp) ?TypeId {
        const ty = self.typeOf(e) orelse return null;
        return switch (self.facts.types.get(ty)) {
            .float, .type_var => ty,
            .float_literal => self.facts.types.float_id,
            else => null,
        };
    }

    /// `pre(left, right)post`. A payload variant literal (`.circle(r: 1)`)
    /// is spelled with its enum type, which the other operand gave it.
    fn emitCall2(self: *Emitter, pre: []const u8, operands: [2]Sexp, post: []const u8) Error!void {
        try self.w.writeAll(pre);
        for (operands, 0..) |o, i| {
            if (i > 0) try self.w.writeAll(", ");
            const variant = o.isKind(.call) and ir.Call.callee(o).isKind(.enum_lit);
            const ty = if (variant) self.typeOf(o) else null;
            if (ty) |t| try self.writeAsOpen(t);
            try self.emitExpr(o);
            if (ty != null) try self.w.writeAll(")");
        }
        try self.w.writeAll(post);
    }

    /// Whether `a == b` compares with `rig.eql` rather than Zig's `==`:
    /// an operand is not a scalar (a `?String`, an object, a payload enum, an
    /// array or slice, an optional of one, an optional error, or a type
    /// parameter's value). `none` compares with any optional by `==`.
    fn comparesStructurally(self: *Emitter, operands: [2]Sexp) bool {
        for (operands) |o| if (self.facts.node(.isNoneLeaf, o)) return false;
        for (operands) |o| {
            const ty = self.typeOf(o) orelse continue;
            const t = self.peelViews(ty);
            // A type with its own `==` compares by it (`rig.eql`).
            if (self.facts.layout(.ownApiOf, .{ t, .Eq }) != null) return true;
            const scalar = switch (self.facts.types.get(t)) {
                .optional => |inner| self.isScalarTy(inner) and !self.isErrorSetTy(inner),
                // A vector's `==` is Zig's, lane by lane.
                .simd => true,
                else => self.isScalarTy(t),
            };
            if (!scalar) return true;
        }
        return false;
    }

    /// An operand whose value is an enum with payloads, or an optional
    /// of one.
    fn isPayloadEnumOperand(self: *Emitter, e: Sexp) bool {
        const ty = self.typeOf(e) orelse return false;
        const t = switch (self.facts.types.get(self.peelViews(ty))) {
            .optional => |inner| inner,
            else => self.peelViews(ty),
        };
        return self.hasPayloadVariants(t);
    }

    /// A number, Bool, plain enum, or error: Zig's `==` compares it.
    fn isScalarTy(self: *Emitter, ty: TypeId) bool {
        return switch (self.facts.types.get(ty)) {
            .int, .float, .bool, .symbol, .int_literal, .float_literal, .any_error, .slot => true,
            .nominal => self.facts.layout(.isPlainEnum, ty) or self.facts.layout(.isErrorSet, ty),
            else => false,
        };
    }

    const OrderOperator = struct {
        /// Strings or byte slices; otherwise a type parameter's or a
        /// plain enum's values.
        bytes: bool,
        /// The `std.math.CompareOperator` name.
        op: []const u8,
        /// The call that tests two byte strings, up to its operands
        /// (`rig.textLess(`, `!rig.textGreater(`).
        test_: []const u8,
    };

    /// How `a < b` (`<=`, `>`, `>=`) lowers when Zig's operator does not
    /// order its operands: text and byte slices, a type parameter's
    /// values, and a plain enum's, which order by the variants' values
    /// (the only enums sema lets an ordering take). Null for numbers and
    /// vectors, whatever their compile-time arguments (`Simd[U8, n]`
    /// orders lane by lane with Zig's `<`).
    fn orderOperator(self: *Emitter, kind: Tag, operands: [2]Sexp) ?OrderOperator {
        var bytes = false;
        var values = false;
        for (operands) |o| {
            const ty = self.typeOf(o) orelse continue;
            const t = self.peelViews(ty);
            switch (self.facts.types.get(t)) {
                .string_view, .static => bytes = true,
                // A byte slice orders by its bytes; any other ordered
                // slice element by element (`rig.compare`).
                .slice => |sl| if (self.facts.types.get(sl.elem) == .int and self.facts.types.get(sl.elem).int.bits == 8 and !self.facts.types.get(sl.elem).int.signed) {
                    bytes = true;
                } else {
                    values = true;
                },
                // A frozen value's handle orders by what it reaches.
                .type_var, .nominal, .parameterized_nominal, .bool, .string, .optional, .array, .shared => values = true,
                else => {},
            }
        }
        if (!bytes and !values) return null;
        return switch (kind) {
            .@"<" => .{ .bytes = bytes, .op = "lt", .test_ = rt(.textLess) ++ "(" },
            .@"<=" => .{ .bytes = bytes, .op = "lte", .test_ = "!" ++ rt(.textGreater) ++ "(" },
            .@">" => .{ .bytes = bytes, .op = "gt", .test_ = rt(.textGreater) ++ "(" },
            .@">=" => .{ .bytes = bytes, .op = "gte", .test_ = "!" ++ rt(.textLess) ++ "(" },
            else => null,
        };
    }

    /// The builtin `left op right` lowers to for `/` and `%`, or null for
    /// float `/`, which is ordinary division. Integer `/` truncates toward
    /// zero (`@divTrunc`), and a type parameter's values divide as their
    /// instance does (`rig.div`). `%` is the remainder with the dividend's
    /// sign (`rig.rem`), for integers and floats alike.
    fn divBuiltin(self: *Emitter, op: Tag, left: Sexp, right: Sexp) ?[]const u8 {
        if (op == .@"%") return rt(.rem);
        if (self.literal_ty) |t| return if (self.facts.types.get(t) == .type_var) rt(.div) else null;
        var builtin: []const u8 = "@divTrunc";
        for ([2]Sexp{ left, right }) |e| {
            const ty = self.typeOf(e) orelse continue;
            switch (self.facts.types.get(self.peelViews(ty))) {
                .float, .float_literal => return null,
                .type_var => builtin = rt(.div),
                else => {},
            }
        }
        return builtin;
    }

    // =========================================================================
    // Output helpers
    // =========================================================================

    fn srcText(self: *Emitter, sexp: Sexp) []const u8 {
        return rig.leafText(self.source, sexp.src);
    }

    fn writeIndent(self: *Emitter, depth: u32) Error!void {
        for (0..depth) |_| try self.w.writeAll("    ");
    }

    /// One indented line.
    fn line(self: *Emitter, comptime f: []const u8, args: anytype) Error!void {
        try self.writeIndent(self.indent);
        try self.w.print(f ++ "\n", args);
    }

    /// `defer rig.poison(&name);` for the hidden `var` `name` (`poison`),
    /// written before its drop's `defer`, so it runs after the drop.
    fn poisonAtExit(self: *Emitter, name: []const u8) Error!void {
        if (self.poison) try self.line("defer " ++ rt(.poison) ++ "(&{s});", .{name});
    }

    /// The tests of `node` known to pass, which emit omits.
    fn provenOf(self: *Emitter, node: Sexp) facts.Proven {
        if (self.no_proofs) return .{};
        return self.facts.node(.provenOf, node);
    }

    /// The tests of `node` known to pass while a flag holds, and the
    /// flag's Zig name: null unless the flag is written (`emitFlag`).
    fn provenIf(self: *Emitter, node: Sexp) ?struct { tests: facts.Proven, flag: []const u8 } {
        if (self.no_proofs) return null;
        const p = self.facts.node(.provenIfOf, node) orelse return null;
        return .{ .tests = p.tests, .flag = self.flag_names.get(p.flag) orelse return null };
    }

    /// The tests an index omits (`rig.checkedOffset`): those `proven`
    /// names, `, .both`, and with a flag, those its tests name too while
    /// it holds, `, .{ .both, .lower, __rig_ok_1 }`.
    fn writeChecks(self: *Emitter, proven: ?[]const u8, cond: anytype) Error!void {
        if (cond) |c| return self.w.print(", .{{ {s}{s}, .{s}, {s} }}", .{ if (proven != null) "." else "", proven orelse "null", provenTests(c.tests).?, c.flag });
        if (proven) |p| try self.w.print(", .{s}", .{p});
    }

    /// The flag made before statement `stmt` (docs/internals/INTERNALS.md,
    /// "Flags"), when the proof pass made one: its tests, each of a
    /// binding or a length as the statement starts, and together.
    ///
    ///     const __rig_ok_7 = rig.okNonneg(i) and rig.okBelow(i, 5, self.words.len); _ = &__rig_ok_7;
    ///
    /// A flag whose bindings emit does not hold by name is not written,
    /// and the tests it would prove are made.
    fn emitFlag(self: *Emitter, stmt: Sexp) Error!void {
        if (self.no_proofs or stmt != .list) return;
        const tests = self.facts.node(.flagOf, stmt) orelse return;
        for (tests) |t| switch (t) {
            .nonneg => |i| if (!self.flagReads(i)) return,
            .below => |b| if (!self.flagReads(b.i) or !self.flagReads(b.s.root)) return,
        };
        const name = try self.fmt("__rig_ok_{d}", .{self.nextId()});
        try self.w.print("const {s} = ", .{name});
        for (tests, 0..) |t, n| {
            if (n > 0) try self.w.writeAll(" and ");
            switch (t) {
                .nonneg => |i| {
                    try self.w.writeAll(rt(.okNonneg) ++ "(");
                    try self.writeFlagRead(i);
                    try self.w.writeAll(")");
                },
                .below => |b| {
                    try self.w.writeAll(rt(.okBelow) ++ "(");
                    try self.writeFlagRead(b.i);
                    try self.w.print(", {d}, ", .{b.k});
                    try self.writeFlagRead(b.s.root);
                    for (b.s.fields) |f| try self.w.print(".{f}", .{ident(f)});
                    try self.w.writeAll(".len)");
                },
            }
        }
        try self.w.print("; _ = &{s}; ", .{name});
        if (self.scopes.items.len == 0) try self.pushScope();
        try self.scopes.items[self.scopes.items.len - 1].flags.append(self.allocator, stmt.list.id);
        try self.flag_names.put(self.allocator, stmt.list.id, name);
    }

    /// Whether a flag can read binding `sym` by its Zig name: a local
    /// emit holds, not as a closure's capture.
    fn flagReads(self: *Emitter, sym: SymbolId) bool {
        const local = self.localBySym(sym) orelse return false;
        return isPlainIdent(local.zig_name);
    }

    /// Binding `sym` as a flag's test reads it.
    fn writeFlagRead(self: *Emitter, sym: SymbolId) Error!void {
        const local = self.localBySym(sym).?;
        try self.w.writeAll(local.zig_name);
        if (local.is_ptr and self.facts.symbols.items[sym].ty == self.facts.types.int_id) try self.w.writeAll(".*");
    }

    /// Report a construct the emitter cannot lower. Sema is responsible
    /// for rejecting it with a proper diagnostic; reaching this is a
    /// compiler bug.
    fn unsupported(self: *Emitter, node: Sexp, what: []const u8) Error {
        const lc = diag.lineCol(self.source, self.facts.node(.startOf, if (node == .nil) self.stmt else node));
        std.debug.print("{d}:{d}: internal error: cannot emit {s} (sema should have rejected it)\n", .{ lc.line, lc.col, what });
        return error.Unsupported;
    }
};

// =============================================================================
// Free helpers
// =============================================================================

/// Whether some block of the Zig `text` declares both `a` and `b`. Text
/// that declares a name in two blocks passes where one of them has both.
fn declaredTogether(gpa: std.mem.Allocator, text: [:0]const u8, a: []const u8, b: []const u8) !bool {
    var blocks: std.ArrayList(struct { a: bool = false, b: bool = false }) = .empty;
    defer blocks.deinit(gpa);
    var open: std.ArrayList(usize) = .empty;
    defer open.deinit(gpa);
    try blocks.append(gpa, .{});
    try open.append(gpa, 0);
    var tokens = std.zig.Tokenizer.init(text);
    while (true) {
        const t = tokens.next();
        switch (t.tag) {
            .eof => break,
            .l_brace => {
                try open.append(gpa, blocks.items.len);
                try blocks.append(gpa, .{});
            },
            .r_brace => if (open.items.len > 1) {
                _ = open.pop();
            },
            .keyword_var, .keyword_const => {
                const name = tokens.next();
                const shown = text[name.loc.start..name.loc.end];
                const at = &blocks.items[open.items[open.items.len - 1]];
                if (std.mem.eql(u8, shown, a)) at.a = true;
                if (std.mem.eql(u8, shown, b)) at.b = true;
                if (at.a and at.b) return true;
            },
            else => {},
        }
    }
    return false;
}

test "a view of a younger name is emitted in one block with it" {
    const gpa = std.testing.allocator;
    const good = "fn go() void {\n var h: H = .{};\n defer drop(&h);\n const x: i64 = 5; // }\n h.v = &x;\n {\n const y = \"}\";\n _ = y;\n }\n}";
    try std.testing.expect(try declaredTogether(gpa, good, "h", "x"));
    // The same with `x` moved into a block that ends before `h` is
    // dropped, and into another function.
    const short = "fn go() void {\n var h: H = .{};\n defer drop(&h);\n {\n const x: i64 = 5;\n h.v = &x;\n }\n}";
    try std.testing.expect(!try declaredTogether(gpa, short, "h", "x"));
    const apart = "fn a() void { var h: H = .{}; }\nfn b() void { const x: i64 = 5; }";
    try std.testing.expect(!try declaredTogether(gpa, apart, "h", "x"));
    try std.testing.expect(!try declaredTogether(gpa, good, "h", "z"));
}

/// Zig spellings of Rig's default numeric types.
const int_zig = "i64";
const float_zig = "f64";

/// Formats a Rig identifier as a Zig identifier (`rig.writeZigIdent`).
const Ident = struct {
    name: []const u8,
    spelling: rig.ZigSpelling = .rig,

    pub fn format(self: Ident, w: *Writer) Writer.Error!void {
        try rig.writeZigIdent(w, self.name, self.spelling);
    }
};

fn ident(name: []const u8) Ident {
    return .{ .name = name };
}

/// A name another file declares exactly so, a function of a standard
/// library Zig file, or one of the compiler's own, whose `__rig_` no name
/// of the program has (`rig.ZigSpelling.exact`).
fn exactIdent(name: []const u8) Ident {
    return .{ .name = name, .spelling = .exact };
}

/// The Zig name of member `name` of error set `set`, declared in the
/// module `owner`: `@"Set.name"`, or `@"mod.Set.name"` for a module other
/// than the root. Zig's errors share one namespace, so each carries its
/// set and module; `rig.print` shows the last two parts, or three for a
/// set named `Error` (`rig.errorShown`).
fn writeErrorName(w: *Writer, owner: Facts, set: []const u8, name: []const u8) Error!void {
    const module = owner.nameModule();
    if (module.len == 0) return w.print("@\"{s}.{s}\"", .{ set, name });
    try w.print("@\"{s}.{s}.{s}\"", .{ module, set, name });
}

/// A literal default value: a number, a string, `true` / `false`,
/// `none`, `.variant`, or a negated number.
fn isDefaultLiteralNode(source: []const u8, e: Sexp) bool {
    return switch (e) {
        .src => |s| blk: {
            const t = rig.leafText(source, s);
            break :blk isLiteralText(t) or std.mem.eql(u8, t, "none");
        },
        .list => e.isKind(.enum_lit) or (e.isKind(.neg) and ir.Neg.operand(e) == .src),
        else => false,
    };
}

/// A default argument value: a literal, written from the source of the
/// module that declares it.
fn writeLiteral(w: *Writer, a: std.mem.Allocator, source: []const u8, e: Sexp) Error!void {
    switch (e) {
        .src => |s| {
            const t = rig.leafText(source, s);
            if (std.mem.eql(u8, t, "none")) return w.writeAll("null");
            if (facts.syntax.isBlockText(t)) return w.writeAll(try facts.syntax.zigLiteral(a, t));
            if (t[0] == '\'') return writeSingleQuoted(w, t);
            // Zig has no `.5`.
            if (t[0] == '.') try w.writeAll("0");
            try w.writeAll(t);
        },
        // `.red`: the variant's name, never read as a literal (`.none`
        // names a variant, not the absent value).
        .list => if (e.isKind(.enum_lit)) {
            try w.print(".{f}", .{ident(rig.leafText(source, ir.EnumLit.name(e).src))});
        } else {
            // `-1`: the sign, then the number.
            try w.writeAll("-");
            try writeLiteral(w, a, source, ir.Neg.operand(e));
        },
        else => {},
    }
}

/// A template's text `body` (`facts.syntax.templateText`) as a Zig string
/// literal: `\{`, `\}`, and `\`` are their characters, a `"` takes a
/// backslash, and every other escape is Zig's own (`checkEscapes`).
fn writeTemplateText(w: *Writer, body: []const u8) Error!void {
    try w.writeAll("\"");
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        const c = body[i];
        if (c == '"') {
            try w.writeAll("\\\"");
        } else if (c == '\n') {
            try w.writeAll("\\n");
        } else if (c == '\\' and i + 1 < body.len) {
            switch (body[i + 1]) {
                '{', '}', '`' => try w.writeByte(body[i + 1]),
                else => try w.writeAll(body[i .. i + 2]),
            }
            i += 1;
        } else try w.writeByte(c);
    }
    try w.writeAll("\"");
}

/// A Rig single-quoted string as a Zig string literal, of the bytes
/// `facts.syntax.SingleQuoted` reads.
fn writeSingleQuoted(w: *Writer, lit: []const u8) Error!void {
    try w.writeAll("\"");
    var it = facts.syntax.SingleQuoted.init(lit);
    while (it.next()) |c| {
        if (c == '"' or c == '\\') try w.writeByte('\\');
        try w.writeByte(c);
    }
    try w.writeAll("\"");
}

fn isPlainIdent(name: []const u8) bool {
    return name.len > 0 and name[0] != '@' and std.mem.findScalar(u8, name, '.') == null;
}

/// Whether Zig could evaluate `e` at compile time. A positive list: a
/// literal, a name of a constant (a module-level binding, a compile-time
/// parameter, a function or a type), a constructor or variant, and an
/// operator, index, field, propagation, `??`, `catch`, ternary, `match`,
/// or clone whose parts all are, and a read view of one, copied out or
/// held.
/// A loop used as a value is taken as one too: Zig folds the loop when
/// what it breaks with is constant, and a `var` costs nothing when it
/// is not. Any other form (a call, a write view, a move, a closure, an
/// extern variable, a form added later) is not.
fn isZigComptimeIn(em: *Emitter, e: Sexp, depth: u8) bool {
    if (depth > 32) return true;
    switch (e) {
        .src => {
            const t = em.srcText(e);
            if (isLiteralText(t) or em.facts.node(.isNoneLeaf, e)) return true;
            // A label or member name, which names no symbol.
            const sym = em.facts.node(.symbolOf, e) orelse return true;
            const sd = em.facts.symbols.items[sym];
            return switch (sd.kind) {
                // A module-level binding is a Zig `pub const`, known at
                // compile time whatever it holds.
                .local => em.facts.isModuleLevel(sym) or sd.flags.comptime_known,
                .param, .capture => sd.flags.comptime_known,
                .function, .type_alias, .generic_type, .generic_param, .nominal_type, .module => true,
                else => false,
            };
        },
        .list => {
            const h = e.kind() orelse return false;
            switch (h) {
                // `?v` copied out where a value goes is `v`; a view held
                // (`P(a: ?top)`, `[?top]`) is `&v`, an address Zig knows
                // when it compiles when `v` is a constant's, and reads
                // through there.
                .read => return isZigComptimeIn(em, ir.Read.operand(e), depth + 1),
                .call => {
                    // A constructor or variant of constant arguments is
                    // constant; a function call is not. A member callee
                    // without a type of its own names a variant or a
                    // type of another module (`emitCallPlain`).
                    const callee = em.facts.node(.calleeOf, e);
                    const ctor = callee.isKind(.enum_lit) or callee.isKind(.dot_type) or
                        (callee == .src and if (em.facts.node(.symbolOf, callee)) |id| em.facts.layout(.isTypeSym, id) else false) or
                        (callee.isKind(.member) and em.facts.node(.typeOf, callee) == null);
                    if (!ctor) return false;
                    for (ir.Call.args(e)) |a| if (!isZigComptimeIn(em, argValue(a), depth + 1)) return false;
                    return true;
                },
                // A value loop (`x = loop` ... `break v`), labeled or not.
                .@"while", .labeled => return true,
                // `+v` of a value that copies is `v` in Zig.
                .clone, .array, .array_fill, .index, .member, .inst, .enum_lit, .builtin, .@"..", .@"if", .match, .block, .propagate, .propagate_none, .@"catch", .@"??", .neg, .not, .@"and", .@"or", .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"<<", .@"<<%", .@">>", .@"&", .@"|", .@"^", .@"==", .@"!=", .@"<", .@">", .@"<=", .@">=" => {
                    for (rig.children(e)) |c| {
                        if (c == .tag or c == .nil) continue;
                        if (!isZigComptimeIn(em, c, depth + 1)) return false;
                    }
                    return true;
                },
                else => return false,
            }
        },
        else => return false,
    }
}

fn isIntZeroText(t: []const u8) bool {
    if (!facts.syntax.isIntLiteralText(t)) return false;
    const v = std.fmt.parseInt(Wide, t, 0) catch return false;
    return v == 0;
}

const isLiteralText = facts.syntax.isLiteralText;

/// An integer or float literal.
fn isNumberText(t: []const u8) bool {
    return facts.syntax.isIntLiteralText(t) or facts.syntax.isFloatLiteralText(t);
}

/// The runtime's name for the tests of an index or byte access known to
/// pass (`rig.Proven`), or null when none is.
fn provenTests(p: facts.Proven) ?[]const u8 {
    if (p.lower and p.upper) return "both";
    if (p.lower) return "lower";
    if (p.upper) return "upper";
    return null;
}

fn isNonNegativeIntLiteral(source: []const u8, s: Sexp) bool {
    if (s != .src) return false;
    const t = rig.leafText(source, s.src);
    for (t) |c| if (!std.ascii.isDigit(c) and c != '_') return false;
    return t.len > 0;
}

const viewedPlace = facts.syntax.viewedPlace;

/// Whether `e` moves a compound value, `<(a if c else b)` or `<(?t)`,
/// emitted as that value, which a postfix after it would not reach
/// whole: anything but a name, a field, an element, or a call.
fn movesCompound(e: Sexp) bool {
    if (!e.isKind(.move)) return false;
    const o = ir.Move.operand(e);
    if (o != .list) return false;
    return !(o.isKind(.member) or o.isKind(.index) or o.isKind(.call));
}

const argValue = facts.syntax.argValue;

const contains = facts.syntax.contains;

/// What the place `e` is a field, an element, or a view of.
fn pathBase(e: Sexp) ?Sexp {
    return switch (e.kind() orelse return null) {
        .member => ir.Member.object(e),
        .index => ir.Index.object(e),
        .write => ir.Write.operand(e),
        .read => ir.Read.operand(e),
        .paren => ir.Paren.value(e),
        else => null,
    };
}

/// The `x.m` that `call` calls, also with compile-time arguments
/// (`x.m[U32, .little](v)`).
fn calledMember(call: Sexp) ?Sexp {
    if (!call.isKind(.call)) return null;
    const called = ir.Call.callee(call);
    const callee = if (called.isKind(.inst)) ir.Inst.object(called) else called;
    return if (callee.isKind(.member)) callee else null;
}

/// `x` of `<x`, or `e` itself.
fn moved(e: Sexp) Sexp {
    return if (e.isKind(.move)) ir.Move.operand(e) else e;
}

/// The place whose text `value` takes: `t` of `<t`, and of `<t ?? x`.
fn rawTaken(value: Sexp) ?Sexp {
    const e = if (value.isKind(.@"??")) ir.@"??".left(value) else value;
    return if (e.isKind(.move)) ir.Move.operand(e) else null;
}

/// `x` of the method call `!x.m(...)`.
fn writtenSelf(call: Sexp) ?Sexp {
    const object = ir.Member.object(calledMember(call) orelse return null);
    return if (object.isKind(.write)) ir.Write.operand(object) else null;
}

/// The same IR node: the same leaf, or the same list.
fn sameNode(a: Sexp, b: Sexp) bool {
    return switch (a) {
        .src => |s| b == .src and b.src.pos == s.pos,
        .list => b == .list and a.items().ptr == b.items().ptr,
        else => false,
    };
}

/// What `sameNode` compares a node by: a leaf's position, or a list's
/// items. Two nodes are the same exactly when their keys are equal.
const PartKey = struct { leaf: bool, at: usize };

fn partKey(n: Sexp) ?PartKey {
    return switch (n) {
        .src => |s| .{ .leaf = true, .at = s.pos },
        .list => .{ .leaf = false, .at = @intFromPtr(n.items().ptr) },
        else => null,
    };
}

fn isTerminatingStmt(s: Sexp) bool {
    const h = s.kind() orelse return false;
    return h == .@"return" or h == .@"break" or h == .@"continue" or h == .panic;
}

// Emitted code never writes through a const pointer or into const
// storage: a Cell lives only behind a shared handle, on the heap, and a
// value that holds one is viewed through a mutable pointer
// (`emitViewPtrTy`), so no cast is ever
// needed, and a write a missed site would make through a `*const T` is a
// Zig compile error rather than undefined behavior. Neither the emitter
// nor the runtime casts constness away, except the runtime's `FnRef.ofFn`,
// which erases a function pointer into a context no code writes through.
test "emit and the runtime cast no constness away" {
    const cast = "@const" ++ "Cast(";
    try std.testing.expectEqual(0, std.mem.count(u8, @embedFile("emit.zig"), cast));
    try std.testing.expectEqual(1, std.mem.count(u8, runtime_source, cast));
    const of_fn = std.mem.indexOf(u8, runtime_source, "pub fn ofFn(").?;
    const end = std.mem.indexOfPos(u8, runtime_source, of_fn, "\n        }\n").?;
    try std.testing.expect(std.mem.indexOf(u8, runtime_source[of_fn..end], cast) != null);
}

// A Rig function value, a `FnRef` view or an owned `Closure`, of a
// function that may fail takes the slot its failure's fields go in, last
// (`emitCallableTy`), and a call that leaves it out fails in Zig in every
// program that reaches it. So every call the runtime makes of one,
// `f.call(...)` or `f.invoke(...)`, builds its arguments with
// `rig.argsWithSlot`, or is listed below with the reason it passes no
// slot: most sit in the branch of a `fallible` test whose function cannot
// fail, and so takes none. A new call is neither until it is decided, and
// a listed call that changes or goes away fails too. Test blocks are not
// read.
test "every runtime call of a function value passes the slot it takes" {
    const Listed = struct { file: []const u8, call: []const u8, why: []const u8 };
    const no_fail = "the branch whose function cannot fail, which takes no slot";
    const method = "an actor's method by name, not a function value: emit gives its arguments, slot and all";
    const listed = [_]Listed{
        .{ .file = "runtime.zig", .call = "return c.invoke(argsFor(n, args))", .why = "`FnRef.ofClosure` passes on the arguments its view was called with, the slot among them where the closure takes one" },
        .{ .file = "runtime.zig", .call = "cb.value.invoke(.{})", .why = "a Signal's subscriber is a `*sub()`, which cannot fail" },
        .{ .file = "runtime.zig", .call = "} else acc = f.call(.{ acc, readView(x) })", .why = no_fail },
        .{ .file = "runtime.zig", .call = "if (f.call(.{readView(&m.ptr[i])})) {", .why = "`List.retain`'s `f` is a `?fun(?T) -> Bool`, which cannot fail" },
        .{ .file = "tasks.zig", .call = "} else c.out[i] = c.f.call(.{rt.readView(&c.xs[i])})", .why = no_fail },
        .{ .file = "tasks.zig", .call = "else c.f.call(.{&c.xs[i]})", .why = no_fail },
        .{ .file = "tasks.zig", .call = "else c.f.call(.{ run, i })", .why = no_fail },
        .{ .file = "tasks.zig", .call = "c.out[i] = c.f.call(.{ s, x })", .why = no_fail },
        .{ .file = "tasks.zig", .call = "} else c.f.call(.{ s, x })", .why = no_fail },
        .{ .file = "tasks.zig", .call = "return self.cost.call(.{rt.readView(&self.xs[i])})", .why = "a `cost:` closure gives an `Int` and cannot fail (`parCost`)" },
        .{ .file = "tasks.zig", .call = "return self.cost.call(.{@as(Int, @intCast(k))})", .why = "a `cost:` closure gives an `Int` and cannot fail (`parCost`)" },
        .{ .file = "tasks.zig", .call = "self.value = self.make.?.value.invoke(.{})", .why = "the function that makes a supervised actor's value cannot fail (`Actor.supervised`)" },
        .{ .file = "tasks.zig", .call = "const value = make.value.invoke(.{})", .why = "the function that makes a supervised actor's value cannot fail (`Actor.supervised`)" },
        .{ .file = "tasks.zig", .call = "c.result = c.actor.invoke(name, c.args)", .why = method },
        .{ .file = "tasks.zig", .call = "return self.invoke(name, args)", .why = method },
        .{ .file = "tasks.zig", .call = "return @TypeOf(box.value).call(box, name, args, depth)", .why = method },
        .{ .file = "net.zig", .call = "return t.f.call(.{t.req})", .why = "`http.serve`'s handler is a `?fun(?Request) -> Response`, which cannot fail" },
        .{ .file = "ordered.zig", .call = "f.call(.{ rt.readView(&entry.key), &entry.value })", .why = "`Map.update`'s `f` is a `?sub(?K, !V)`, which cannot fail" },
        .{ .file = "ordered.zig", .call = "f.call(.{rt.readView(&e.key)})", .why = "`Set.retain`'s `f` is a `?fun(?K) -> Bool`, which cannot fail" },
        .{ .file = "ordered.zig", .call = "f.call(.{ rt.readView(&e.key), &e.value })", .why = "`Map.retain`'s `f` is a `?fun(?K, !V) -> Bool`, which cannot fail" },
        .{ .file = "unordered.zig", .call = "f.call(.{ rt.readView(&entry.key), &entry.value })", .why = "`HashMap.update`'s `f` is a `?sub(?K, !V)`, which cannot fail" },
        .{ .file = "unordered.zig", .call = "f.call(.{ rt.readView(&e.key), &e.value })", .why = "`HashMap.retain`'s `f` is a `?fun(?K, !V) -> Bool`, which cannot fail" },
        .{ .file = "unordered.zig", .call = "f.call(.{rt.readView(&e.key)})", .why = "`HashSet.retain`'s `f` is a `?fun(?K) -> Bool`, which cannot fail" },
    };
    const Source = struct { file: []const u8, text: []const u8 };
    const sources = [_]Source{
        .{ .file = "runtime.zig", .text = runtime_source },
        .{ .file = "tasks.zig", .text = tasks_source },
        .{ .file = "sched.zig", .text = sched_source },
        .{ .file = "alloc.zig", .text = alloc_source },
        .{ .file = "net.zig", .text = net_source },
        .{ .file = "table.zig", .text = table_source },
        .{ .file = "ordered.zig", .text = ordered_source },
        .{ .file = "unordered.zig", .text = unordered_source },
    };
    var used: [listed.len]u32 = @splat(0);
    var unlisted: u32 = 0;
    var through_slot: u32 = 0;
    for (sources) |src| {
        var line_no: u32 = 0;
        var in_test = false;
        var lines = std.mem.splitScalar(u8, src.text, '\n');
        while (lines.next()) |line| {
            line_no += 1;
            if (in_test) {
                in_test = !std.mem.eql(u8, line, "}");
                continue;
            }
            if (std.mem.startsWith(u8, line, "test \"")) {
                in_test = true;
                continue;
            }
            const code = std.mem.trimStart(u8, line, " ");
            if (std.mem.startsWith(u8, code, "//")) continue;
            for ([_][]const u8{ ".call(", ".invoke(" }) |pat| {
                var at: usize = 0;
                while (std.mem.indexOfPos(u8, line, at, pat)) |i| : (at = i + pat.len) {
                    const rest = line[i + pat.len ..];
                    if (std.mem.startsWith(u8, rest, "rt.argsWithSlot(") or std.mem.startsWith(u8, rest, "argsWithSlot(")) {
                        through_slot += 1;
                        continue;
                    }
                    const k = for (listed, 0..) |l, k| {
                        if (!std.mem.eql(u8, l.file, src.file)) continue;
                        const j = std.mem.indexOf(u8, line, l.call) orelse continue;
                        if (j <= i and i < j + l.call.len) break k;
                    } else {
                        std.debug.print("src/{s}:{d}: a call of a function value neither builds its arguments with `" ++ rt(.argsWithSlot) ++ "` nor is listed: {s}\n", .{ src.file, line_no, code });
                        unlisted += 1;
                        continue;
                    };
                    used[k] += 1;
                }
            }
        }
    }
    for (listed, used) |l, n| if (n != 1) {
        std.debug.print("src/{s}: the listed call `{s}` is made {d} times, not once\n", .{ l.file, l.call, n });
        unlisted += 1;
    };
    try std.testing.expectEqual(0, unlisted);
    // The scan sees the calls that pass a slot: par.map, par.each,
    // par.workers, reduce, and isolate.
    try std.testing.expect(through_slot >= 5);
}

test "placeSites takes the marks out and names the line and column after each" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text = "fn f() !void {\n    \x00a.rig:2:3\x00try g();\n    \x00a.rig:3:5\x00return error.E;\n}\n";
    const placed = try placeSites(arena.allocator(), text);
    try std.testing.expectEqualStrings("fn f() !void {\n    try g();\n    return error.E;\n}\n", placed.zig);
    try std.testing.expectEqualStrings("2:5 a.rig:2:3\\n3:5 a.rig:3:5\\n", placed.sites);
    const two = try placeSites(arena.allocator(), "x(\x00b.rig:1:1\x00try f(), \x00b.rig:1:9\x00try g());\n");
    try std.testing.expectEqualStrings("x(try f(), try g());\n", two.zig);
    try std.testing.expectEqualStrings("1:3 b.rig:1:1\\n1:12 b.rig:1:9\\n", two.sites);
    const plain = try placeSites(arena.allocator(), "const x = 1;\n");
    try std.testing.expectEqualStrings("const x = 1;\n", plain.zig);
    try std.testing.expectEqualStrings("", plain.sites);
    try std.testing.expectEqualStrings("", plain.lines);
}

/// A line's mark, as `Emitter.writeMark` writes it, of a place in `in`.
inline fn markedAt(comptime line: u32, comptime col: u32, comptime in: []const u8) []const u8 {
    const place: MarkedPlace = .{ .line = line, .col = col };
    return comptime if (in.len == 0) &([1]u8{line_mark} ++ place.bytes()) else [1]u8{named_mark} ++ place.bytes() ++ in ++ [1]u8{named_mark};
}

test "a marked place keeps its line and column" {
    for ([_]MarkedPlace{ .{}, .{ .line = 1, .col = 1 }, .{ .line = 127, .col = 128 }, .{ .line = 34001, .col = 16384 }, .{ .line = (1 << 28) - 1, .col = (1 << 21) - 1 } }) |p| {
        const b = p.bytes();
        for (b) |x| try std.testing.expect(x >= 0x80);
        try std.testing.expectEqual(p, MarkedPlace.of(&b));
    }
}

test "placeSites reads a text of any length" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    for (0..200) |n| {
        const pad = try arena.allocator().alloc(u8, n);
        @memset(pad, 'x');
        const text = try std.mem.concat(arena.allocator(), u8, &.{ pad, "\n", pad, markedAt(10, 2, "a.rig\t") ++ "y;" ++ markedAt(0, 0, ""), pad, "\n\x00a.rig:3:4\x00z" ++ markedAt(11, 2, "") ++ "w", pad });
        const placed = try placeSites(arena.allocator(), text);
        try std.testing.expectEqualStrings(try std.mem.concat(arena.allocator(), u8, &.{ pad, "\n", pad, "y;", pad, "\nzw", pad }), placed.zig);
        try std.testing.expectEqualStrings("3:1 a.rig:3:4\\n", placed.sites);
        try std.testing.expectEqualStrings(try arena.allocator().print("=a.rig\\t\\n2:{d} 10:2\\n0:{d}\\n1:2 11:2\\n", .{ n + 1, n + 3 }), placed.lines);
    }
}

test "placeSites writes a name as a Zig string literal holds it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text = "\x001:1\x00a();" ++ markedAt(2, 12345, "d\u{e9} \"q\\.rig\t in f") ++ "b();\n" ++ @as([1233]u8, @splat('\n')) ++ markedAt(3, 100, "") ++ "c();";
    const placed = try placeSites(arena.allocator(), text);
    try std.testing.expectEqualStrings("1:1 1:1\\n", placed.sites);
    try std.testing.expectEqualStrings("=d\u{e9} \\\"q\\\\.rig\\t in f\\n1:5 2:12345\\n1234:1 3:100\\n", placed.lines);
}

test "placeSites names each line's Zig place, under its file and function" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text = "fn f() void " ++ markedAt(1, 1, "a.rig\t in f") ++ "{\n    " ++ markedAt(2, 3, "") ++ "g(\x00a.rig:2:5\x00try h());\n}\n" ++ markedAt(0, 0, "") ++ "fn k() void " ++ markedAt(4, 1, "a.rig\t in k") ++ "{}\n";
    const placed = try placeSites(arena.allocator(), text);
    try std.testing.expectEqualStrings("fn f() void {\n    g(try h());\n}\nfn k() void {}\n", placed.zig);
    try std.testing.expectEqualStrings("2:7 a.rig:2:5\\n", placed.sites);
    try std.testing.expectEqualStrings("=a.rig\\t in f\\n1:13 1:1\\n1:5 2:3\\n2:1\\n=\\t in k\\n0:13 4:1\\n", placed.lines);
    // Of two marks with no code between them, the second.
    const next = try placeSites(arena.allocator(), markedAt(0, 0, "") ++ "  );" ++ markedAt(3, 3, "b.rig\t") ++ "y;\n");
    try std.testing.expectEqualStrings("  );y;\n", next.zig);
    try std.testing.expectEqualStrings("=b.rig\\t\\n1:5 3:3\\n", next.lines);
}
