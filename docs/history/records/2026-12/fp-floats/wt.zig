// Times Rig's float printing, old (Ryu) against new (fp): writeFloat into a
// fixed buffer, and std.math's shortest_bits. Usage: wt ROUNDS
const std = @import("std");
const cmp = @import("cmp.zig");

var io: std.Io = undefined;

fn timeWrite(comptime T: type, comptime f: anytype, xs: []const T, reps: usize) u64 {
    var buf: [128]u8 = undefined;
    var total: usize = 0;
    const t0 = std.Io.Clock.awake.now(io);
    for (0..reps) |_| for (xs) |x| {
        var w = std.Io.Writer.fixed(&buf);
        f(&w, x) catch unreachable;
        total += w.buffered().len;
    };
    std.mem.doNotOptimizeAway(total);
    return @intCast(t0.untilNow(io, .awake).toNanoseconds());
}

fn timeBits(comptime f: anytype, xs: []const f64, reps: usize) u64 {
    var acc: u128 = 0;
    const t0 = std.Io.Clock.awake.now(io);
    for (0..reps) |_| for (xs) |x| {
        acc +%= f(x);
    };
    std.mem.doNotOptimizeAway(acc);
    return @intCast(t0.untilNow(io, .awake).toNanoseconds());
}

fn report(label: []const u8, n: usize, old: u64, new: u64) void {
    const o = @as(f64, @floatFromInt(old)) / @as(f64, @floatFromInt(n));
    const w = @as(f64, @floatFromInt(new)) / @as(f64, @floatFromInt(n));
    std.debug.print("{s}: old {d:.2} ns, fp {d:.2} ns, fp {d:.1}% {s}\n", .{ label, o, w, @abs(o / w - 1) * 100, if (w < o) "faster" else "slower" });
}

fn bench(comptime T: type, label: []const u8, xs: []const T, rounds: usize) void {
    const reps = 20_000_000 / xs.len;
    var b = [2]u64{ std.math.maxInt(u64), std.math.maxInt(u64) };
    for (0..rounds) |k| {
        if (k % 2 == 0) {
            b[0] = @min(b[0], timeWrite(T, cmp.writeOld, xs, reps));
            b[1] = @min(b[1], timeWrite(T, cmp.writeNew, xs, reps));
        } else {
            b[1] = @min(b[1], timeWrite(T, cmp.writeNew, xs, reps));
            b[0] = @min(b[0], timeWrite(T, cmp.writeOld, xs, reps));
        }
    }
    report(label, reps * xs.len, b[0], b[1]);
    if (T == f64) {
        var c = [2]u64{ std.math.maxInt(u64), std.math.maxInt(u64) };
        for (0..rounds) |k| {
            if (k % 2 == 0) {
                c[0] = @min(c[0], timeBits(cmp.bitsOld, xs, reps));
                c[1] = @min(c[1], timeBits(cmp.bitsNew, xs, reps));
            } else {
                c[1] = @min(c[1], timeBits(cmp.bitsNew, xs, reps));
                c[0] = @min(c[0], timeBits(cmp.bitsOld, xs, reps));
            }
        }
        var l: [64]u8 = undefined;
        report(std.fmt.bufPrint(&l, "{s} shortest_bits", .{label}) catch unreachable, reps * xs.len, c[0], c[1]);
    }
}

pub fn main(init: std.process.Init) !void {
    io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const rounds = try std.fmt.parseInt(usize, args[1], 0);
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    const n = 100_000;
    const any = try arena.alloc(f64, n);
    const short = try arena.alloc(f64, n);
    const ints = try arena.alloc(f64, n);
    const unit = try arena.alloc(f64, n);
    const f32s = try arena.alloc(f32, n);
    for (0..n) |i| {
        any[i] = @bitCast(r.int(u64) & 0x7fefffffffffffff);
        short[i] = @as(f64, @floatFromInt(r.uintLessThan(u32, 100000))) / 100.0;
        ints[i] = @floatFromInt(r.int(i32));
        unit[i] = r.float(f64);
        f32s[i] = @bitCast(r.int(u32) & 0x7f7fffff);
    }
    bench(f64, "f64 random bits", any, rounds);
    bench(f64, "f64 short decimals", short, rounds);
    bench(f64, "f64 integers", ints, rounds);
    bench(f64, "f64 in [0,1)", unit, rounds);
    bench(f32, "f32 random bits", f32s, rounds);
}
