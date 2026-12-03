//! The Zig half of tools/fp-diff.py: reads the lines of the file its
//! argument names and writes one line for each, what src/fp and Zig's
//! std make of it, for the Python half to check against an exact
//! reference.
//!
//!     p16 TEXT   fp.parse(f16, TEXT) and std.fmt.parseFloat(f16, TEXT):
//!                `BITS BITS`, each the float's bits in hex or `err`
//!     s64 HEX    the f64 whose bits are HEX: fp.shortest's digits and
//!                exponent, then std's `{e}` text: `M E TEXT`
//!
//! The width is one of 16, 32, 64, 80, 128. Run by tools/fp-diff.py:
//!
//!     zig build-exe -OReleaseSafe --dep fp -Mroot=tools/fp_diff.zig -Mfp=src/fp/fp.zig
//!     ./fp_diff INPUT > OUTPUT
const std = @import("std");
const fp = @import("fp");

fn bitsOf(comptime F: type, f: F) @Int(.unsigned, @bitSizeOf(F)) {
    return @bitCast(f);
}

fn parseLine(comptime F: type, w: *std.Io.Writer, text: []const u8) !void {
    if (fp.parse(F, text)) |f| {
        try w.print("{x}", .{bitsOf(F, f)});
    } else |_| try w.writeAll("err");
    try w.writeByte(' ');
    if (std.fmt.parseFloat(F, text)) |f| {
        try w.print("{x}", .{bitsOf(F, f)});
    } else |_| try w.writeAll("err");
    try w.writeByte('\n');
}

fn shortestLine(comptime F: type, w: *std.Io.Writer, hex: []const u8) !void {
    const U = @Int(.unsigned, @bitSizeOf(F));
    const u = try std.fmt.parseInt(U, hex, 16);
    const f: F = @bitCast(u);
    const d = fp.shortest(f);
    try w.print("{d} {d} {e}\n", .{ d.m, d.e, f });
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 2) std.process.fatal("usage: fp_diff INPUT", .{});
    const input = try std.Io.Dir.cwd().readFileAlloc(io, args[1], arena, .unlimited);
    var buf: [1 << 16]u8 = undefined;
    var fw = std.Io.File.stdout().writerStreaming(io, &buf);
    const w = &fw.interface;
    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const space = std.mem.findScalar(u8, line, ' ') orelse return error.BadLine;
        const op = line[0..space];
        const rest = line[space + 1 ..];
        inline for (.{ f16, f32, f64, f80, f128 }) |F| {
            const width = std.fmt.comptimePrint("{d}", .{@bitSizeOf(F)});
            if (std.mem.eql(u8, op, "p" ++ width)) try parseLine(F, w, rest);
            if (std.mem.eql(u8, op, "s" ++ width)) try shortestLine(F, w, rest);
        }
    }
    try w.flush();
}
