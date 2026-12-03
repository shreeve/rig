// std.text.parse_float: the old (Zig 0.17 std.fmt.parseFloat) against the
// vendored fp.parse. Usage:
//   pf fuzz SEED COUNT          compare results on random text
//   pf corpus FILE...           compare on every number in the files
//   pf time ROUNDS FILE...      time both on every number in the files, interleaved
//   pf timegen ROUNDS KIND      time on generated text: short | shortest | long
const std = @import("std");
const fp = @import("fp");

const ParseError = error{ invalid, overflow };

fn parseOld(s: []const u8) ParseError!f64 {
    const rest = if (s.len > 0 and (s[0] == '+' or s[0] == '-')) s[1..] else s;
    if (std.mem.findScalar(u8, rest, '_') != null) return error.invalid;
    if (rest.len >= 2 and rest[0] == '0' and (rest[1] == 'x' or rest[1] == 'X')) return error.invalid;
    const x = std.fmt.parseFloat(f64, s) catch return error.invalid;
    if (std.math.isInf(x) and std.ascii.toLower(rest[0]) != 'i') return error.overflow;
    return x;
}

fn parseNew(s: []const u8) ParseError!f64 {
    const rest = if (s.len > 0 and (s[0] == '+' or s[0] == '-')) s[1..] else s;
    if (std.mem.findScalar(u8, rest, '_') != null) return error.invalid;
    if (rest.len >= 2 and rest[0] == '0' and (rest[1] == 'x' or rest[1] == 'X')) return error.invalid;
    const x = fp.parse(f64, s) catch return error.invalid;
    if (std.math.isInf(x) and std.ascii.toLower(rest[0]) != 'i') return error.overflow;
    return x;
}

const Res = union(enum) { ok: u64, err: ParseError };
fn res(r: ParseError!f64) Res {
    const x = r catch |e| return .{ .err = e };
    // every NaN alike: only that it is one matters
    if (std.math.isNan(x)) return .{ .ok = 0x7ff8000000000000 };
    return .{ .ok = @bitCast(x) };
}

var mismatches: u64 = 0;
fn check(s: []const u8) void {
    const a = res(parseOld(s));
    const b = res(parseNew(s));
    if (!std.meta.eql(a, b)) {
        mismatches += 1;
        if (mismatches <= 30) std.debug.print("MISMATCH \"{s}\": old {any} new {any}\n", .{ s, a, b });
    }
}

fn genFuzz(r: std.Random, buf: []u8) []const u8 {
    const kind = r.uintLessThan(u32, 6);
    var n: usize = 0;
    if (kind == 0) {
        // any bytes from a float's alphabet
        const alpha = "0123456789012345678901234567890123456789..eE+-_xXinfatyINFp ";
        const len = r.uintLessThan(usize, 30);
        for (0..len) |_| {
            buf[n] = alpha[r.uintLessThan(usize, alpha.len)];
            n += 1;
        }
        return buf[0..n];
    }
    // well formed: sign, digits, point, digits, exponent
    if (r.boolean()) {
        buf[n] = if (r.boolean()) '-' else '+';
        n += 1;
    }
    const int_digits = switch (kind) {
        1 => r.uintLessThan(usize, 4),
        2 => r.uintLessThan(usize, 20),
        3 => r.uintLessThan(usize, 60),
        else => r.uintLessThan(usize, 800),
    };
    const lead_zeros = if (r.uintLessThan(u32, 4) == 0) r.uintLessThan(usize, 30) else 0;
    for (0..lead_zeros) |_| {
        buf[n] = '0';
        n += 1;
    }
    for (0..int_digits) |_| {
        buf[n] = '0' + r.uintLessThan(u8, 10);
        n += 1;
    }
    if (r.boolean()) {
        buf[n] = '.';
        n += 1;
        const frac = switch (kind) {
            1, 2 => r.uintLessThan(usize, 20),
            else => r.uintLessThan(usize, 400),
        };
        // runs of 0s or 9s near halfway cases
        const fill: ?u8 = switch (r.uintLessThan(u32, 4)) {
            0 => '0',
            1 => '9',
            else => null,
        };
        for (0..frac) |k| {
            buf[n] = if (fill != null and k > 2 and r.uintLessThan(u32, 10) != 0) fill.? else '0' + r.uintLessThan(u8, 10);
            n += 1;
        }
    }
    if (r.boolean()) {
        buf[n] = if (r.boolean()) 'e' else 'E';
        n += 1;
        switch (r.uintLessThan(u32, 3)) {
            0 => {},
            1 => {
                buf[n] = '-';
                n += 1;
            },
            else => {
                buf[n] = '+';
                n += 1;
            },
        }
        const e = switch (r.uintLessThan(u32, 4)) {
            0 => r.uintLessThan(u32, 30),
            1 => r.uintLessThan(u32, 400),
            2 => 280 + r.uintLessThan(u32, 70),
            else => r.uintLessThan(u32, 100000),
        };
        n += (std.fmt.bufPrint(buf[n..], "{d}", .{e}) catch unreachable).len;
    }
    return buf[0..n];
}

fn genHalfway(r: std.Random, buf: []u8) []const u8 {
    // the exact decimal of a halfway point between two floats, perturbed
    const u = r.int(u64) & 0x7fefffffffffffff;
    const x: f64 = @bitCast(u);
    const y = std.math.nextAfter(f64, x, std.math.inf(f64));
    // midpoint as f128, rendered with enough digits
    const mid: f128 = (@as(f128, x) + @as(f128, y)) / 2;
    const s = std.fmt.bufPrint(buf, "{e:.40}", .{mid}) catch unreachable;
    if (r.boolean() and s.len > 5) {
        // flip the last digit before the exponent
        const epos = std.mem.findScalar(u8, s, 'e').?;
        buf[epos - 1] = '0' + r.uintLessThan(u8, 10);
    }
    return s;
}

fn numbersOf(arena: std.mem.Allocator, text: []const u8, out: *std.ArrayList([]const u8)) !void {
    // every JSON number token
    var i: usize = 0;
    var in_str = false;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (in_str) {
            if (c == '\\') i += 1 else if (c == '"') in_str = false;
            continue;
        }
        if (c == '"') {
            in_str = true;
            continue;
        }
        if (c == '-' or (c >= '0' and c <= '9')) {
            const start = i;
            while (i < text.len and (std.ascii.isDigit(text[i]) or text[i] == '-' or text[i] == '+' or text[i] == '.' or text[i] == 'e' or text[i] == 'E')) i += 1;
            try out.append(arena, text[start..i]);
        }
    }
}

var io: std.Io = undefined;
fn timeOnce(comptime f: anytype, nums: []const []const u8, reps: usize) u64 {
    var sum: u64 = 0;
    const t0 = std.Io.Clock.awake.now(io);
    for (0..reps) |_| {
        for (nums) |s| {
            const x = f(s) catch 0;
            sum +%= @bitCast(x);
        }
    }
    const ns: u64 = @intCast(t0.untilNow(io, .awake).toNanoseconds());
    std.mem.doNotOptimizeAway(sum);
    return ns;
}

fn timeBoth(label: []const u8, nums: []const []const u8, rounds: usize) void {
    var bytes: usize = 0;
    for (nums) |s| bytes += s.len;
    const reps = @max(1, 20_000_000 / @max(nums.len, 1));
    var best = [2]u64{ std.math.maxInt(u64), std.math.maxInt(u64) };
    for (0..rounds) |k| {
        if (k % 2 == 0) {
            best[0] = @min(best[0], timeOnce(parseOld, nums, reps));
            best[1] = @min(best[1], timeOnce(parseNew, nums, reps));
        } else {
            best[1] = @min(best[1], timeOnce(parseNew, nums, reps));
            best[0] = @min(best[0], timeOnce(parseOld, nums, reps));
        }
    }
    const per = @as(f64, @floatFromInt(nums.len * reps));
    const o = @as(f64, @floatFromInt(best[0])) / per;
    const n = @as(f64, @floatFromInt(best[1])) / per;
    std.debug.print("{s}: {d} numbers, {d:.1} bytes avg: old {d:.2} ns, fp {d:.2} ns, fp {d:.1}% {s}\n", .{ label, nums.len, @as(f64, @floatFromInt(bytes)) / @as(f64, @floatFromInt(nums.len)), o, n, @abs(o / n - 1) * 100, if (n < o) "faster" else "slower" });
}

fn gen(r: std.Random, arena: std.mem.Allocator, kind: []const u8, count: usize) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (0..count) |_| {
        var buf: [64]u8 = undefined;
        const s: []const u8 = if (std.mem.eql(u8, kind, "short"))
            // what people type: 1-3 int digits, 0-4 frac digits
            std.fmt.bufPrint(&buf, "{d}.{d}", .{ r.uintLessThan(u32, 1000), r.uintLessThan(u32, 10000) }) catch unreachable
        else if (std.mem.eql(u8, kind, "shortest"))
            // what a printer writes: shortest round-trip of a random double
            std.fmt.bufPrint(&buf, "{e}", .{@as(f64, @bitCast(r.int(u64) & 0x7fefffffffffffff))}) catch unreachable
        else if (std.mem.eql(u8, kind, "uniform"))
            std.fmt.bufPrint(&buf, "{d}", .{r.float(f64)}) catch unreachable
        else
            // more than 19 digits: the slow path
            std.fmt.bufPrint(&buf, "{d}.{d}{d}", .{ r.int(u64), r.int(u64), r.int(u32) }) catch unreachable;
        try out.append(arena, try arena.dupe(u8, s));
    }
    return out.items;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    const mode = args[1];
    if (std.mem.eql(u8, mode, "fuzz")) {
        const seed = try std.fmt.parseInt(u64, args[2], 0);
        const count = try std.fmt.parseInt(u64, args[3], 0);
        var prng = std.Random.DefaultPrng.init(seed);
        const r = prng.random();
        var buf: [4096]u8 = undefined;
        for (0..count) |k| {
            check(if (k % 8 == 7) genHalfway(r, &buf) else genFuzz(r, &buf));
        }
        std.debug.print("fuzz {d}: checked {d}, mismatches {d}\n", .{ seed, count, mismatches });
    } else if (std.mem.eql(u8, mode, "corpus") or std.mem.eql(u8, mode, "time")) {
        const rounds: usize = if (std.mem.eql(u8, mode, "time")) try std.fmt.parseInt(usize, args[2], 0) else 0;
        const files = args[if (rounds > 0) 3 else 2..];
        for (files) |path| {
            const text = try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .unlimited);
            var nums: std.ArrayList([]const u8) = .empty;
            try numbersOf(arena, text, &nums);
            if (rounds == 0) {
                for (nums.items) |s| check(s);
                std.debug.print("{s}: checked {d}, mismatches {d}\n", .{ std.fs.path.basename(path), nums.items.len, mismatches });
            } else timeBoth(std.fs.path.basename(path), nums.items, rounds);
        }
    } else if (std.mem.eql(u8, mode, "timegen")) {
        const rounds = try std.fmt.parseInt(usize, args[2], 0);
        var prng = std.Random.DefaultPrng.init(42);
        for (args[3..]) |kind| timeBoth(kind, try gen(prng.random(), arena, kind, 100_000), rounds);
    }
    if (mismatches != 0) std.process.exit(1);
}
