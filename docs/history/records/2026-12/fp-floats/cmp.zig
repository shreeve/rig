// Compares Rig's old float printing (Zig 0.17's Ryu) with the new (vendored fp).
// Usage: cmp f32 LO HI | cmp f16 | cmp f64 SEED COUNT | cmp f64special | cmp f128 SEED COUNT
const std = @import("std");
const builtin = @import("builtin");
const fp = @import("fp");

fn floatText(buf: []u8, negative: bool, digits: []const u8, n: i32) []const u8 {
    var out = std.Io.Writer.fixed(buf);
    const k: i32 = @intCast(digits.len);
    if (negative) out.writeByte('-') catch unreachable;
    if (k <= n and n <= 21) {
        out.writeAll(digits) catch unreachable;
        out.splatByteAll('0', @intCast(n - k)) catch unreachable;
        out.writeAll(".0") catch unreachable;
    } else if (0 < n and n <= 21) {
        const point: usize = @intCast(n);
        out.print("{s}.{s}", .{ digits[0..point], digits[point..] }) catch unreachable;
    } else if (-6 < n and n <= 0) {
        out.writeAll("0.") catch unreachable;
        out.splatByteAll('0', @intCast(-n)) catch unreachable;
        out.writeAll(digits) catch unreachable;
    } else {
        out.writeAll(digits[0..1]) catch unreachable;
        if (k > 1) out.print(".{s}", .{digits[1..]}) catch unreachable;
        out.print("e{d}", .{n - 1}) catch unreachable;
    }
    return out.buffered();
}

pub fn writeOld(w: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    const T = @TypeOf(value);
    if (std.math.isNan(value)) return w.writeAll("nan");
    if (std.math.isInf(value)) return w.writeAll(if (value < 0) "-inf" else "inf");
    const D = if (@bitSizeOf(T) <= 64) u64 else u128;
    const tables = if (D == u128)
        &std.fmt.float.Backend128_Tables
    else if (builtin.mode == .small)
        &std.fmt.float.Backend64_TablesSmall
    else
        &std.fmt.float.Backend64_TablesFull;
    const explicit = std.math.floatMantissaBits(T) != std.math.floatFractionalBits(T);
    const bits: @Int(.unsigned, @bitSizeOf(T)) = @bitCast(value);
    const d = std.fmt.float.binaryToDecimal(D, bits, std.math.floatMantissaBits(T), std.math.floatExponentBits(T), explicit, tables);
    var digits: [40]u8 = undefined;
    const shown = std.fmt.bufPrint(&digits, "{d}", .{d.mantissa}) catch unreachable;
    const n: i32 = if (d.mantissa == 0) 1 else d.exponent + @as(i32, @intCast(shown.len));
    var buf: [64]u8 = undefined;
    try w.writeAll(floatText(&buf, d.sign, shown, n));
}

pub fn writeNew(w: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    if (std.math.isNan(value)) return w.writeAll("nan");
    if (std.math.isInf(value)) return w.writeAll(if (value < 0) "-inf" else "inf");
    var buf: [64]u8 = undefined;
    const negative = std.math.signbit(value);
    if (value == 0) return w.writeAll(floatText(&buf, negative, "0", 1));
    const d = fp.shortest(value);
    var digits: [40]u8 = undefined;
    const shown = std.fmt.bufPrint(&digits, "{d}", .{d.m}) catch unreachable;
    try w.writeAll(floatText(&buf, negative, shown, d.e + @as(i32, @intCast(shown.len))));
}

pub fn bitsOld(x: f64) u128 {
    const d = std.fmt.float.binaryToDecimal(u64, @as(u64, @bitCast(x)), 52, 11, false, &std.fmt.float.Backend64_TablesFull);
    if (d.mantissa == 0) return 0;
    var m = d.mantissa;
    var e: i64 = d.exponent;
    while (m % 10 == 0) {
        m /= 10;
        e += 1;
    }
    return @as(u128, @as(u64, @bitCast(e))) << 64 | m;
}

pub fn bitsNew(x: f64) u128 {
    if (x == 0) return 0;
    const d = fp.shortest(x);
    const e: i64 = d.e;
    return @as(u128, @as(u64, @bitCast(e))) << 64 | d.m;
}

var mismatches: u64 = 0;

fn check(comptime T: type, v: T) void {
    var a: [128]u8 = undefined;
    var b: [128]u8 = undefined;
    var wa = std.Io.Writer.fixed(&a);
    var wb = std.Io.Writer.fixed(&b);
    writeOld(&wa, v) catch unreachable;
    writeNew(&wb, v) catch unreachable;
    var bad = !std.mem.eql(u8, wa.buffered(), wb.buffered());
    if (T == f64 and std.math.isFinite(v)) bad = bad or bitsOld(v) != bitsNew(v);
    if (bad) {
        mismatches += 1;
        if (mismatches <= 20) {
            const U = @Int(.unsigned, @bitSizeOf(T));
            std.debug.print("MISMATCH {s} 0x{x}: old {s} new {s}\n", .{ @typeName(T), @as(U, @bitCast(v)), wa.buffered(), wb.buffered() });
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const mode = args[1];
    var count: u64 = 0;
    if (std.mem.eql(u8, mode, "f32")) {
        const lo = try std.fmt.parseInt(u64, args[2], 0);
        const hi = try std.fmt.parseInt(u64, args[3], 0);
        var i = lo;
        while (i < hi) : (i += 1) check(f32, @bitCast(@as(u32, @intCast(i))));
        count = hi - lo;
    } else if (std.mem.eql(u8, mode, "f16")) {
        for (0..65536) |i| check(f16, @bitCast(@as(u16, @intCast(i))));
        count = 65536;
    } else if (std.mem.eql(u8, mode, "f64") or std.mem.eql(u8, mode, "f128")) {
        const seed = try std.fmt.parseInt(u64, args[2], 0);
        count = try std.fmt.parseInt(u64, args[3], 0);
        var r = std.Random.DefaultPrng.init(seed);
        const rand = r.random();
        for (0..count) |k| {
            if (std.mem.eql(u8, mode, "f64")) {
                var u = rand.int(u64);
                // a third of draws: a short decimal or an integer, the values people print
                switch (k % 3) {
                    0 => {},
                    1 => u = @bitCast(@as(f64, @floatFromInt(rand.int(i32))) / std.math.pow(f64, 10, @floatFromInt(rand.uintLessThan(u32, 20)))),
                    else => u = @bitCast(@as(f64, @floatFromInt(rand.int(i64) >> @intCast(rand.uintLessThan(u32, 63))))),
                }
                check(f64, @bitCast(u));
            } else check(f128, @bitCast(rand.int(u128)));
        }
    } else if (std.mem.eql(u8, mode, "f64special")) {
        // every power of two, its neighbours, and every exponent's extremes
        var e: u64 = 0;
        while (e < 2048) : (e += 1) {
            for ([_]u64{ 0, 1, 2, 3, 0xfffffffffffff, 0xffffffffffffe, 0x8000000000000, 0x7ffffffffffff }) |m| {
                for ([_]u64{ 0, 1 }) |s| {
                    check(f64, @bitCast(s << 63 | e << 52 | m));
                    count += 1;
                }
            }
        }
        // every integer up to 2^24 and every power of ten's neighbours
        for (0..1 << 24) |i| check(f64, @floatFromInt(i));
        count += 1 << 24;
        var p: i32 = -330;
        while (p <= 310) : (p += 1) {
            const x = std.fmt.parseFloat(f64, std.fmt.bufPrint(&tmpbuf, "1e{d}", .{p}) catch unreachable) catch unreachable;
            const u: u64 = @bitCast(x);
            var d: i64 = -8;
            while (d <= 8) : (d += 1) {
                check(f64, @bitCast(u +% @as(u64, @bitCast(d))));
                count += 1;
            }
        }
    }
    std.debug.print("{s} {s}: checked {d}, mismatches {d}\n", .{ mode, if (args.len > 2) args[2] else "", count, mismatches });
    if (mismatches != 0) std.process.exit(1);
}
var tmpbuf: [32]u8 = undefined;
