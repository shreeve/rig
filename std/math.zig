//! `std.math`: the Float functions, on Zig's builtins and `std.math`.

const std = @import("std");
const rig = @import("../runtime.zig");

pub fn sqrt(x: f64) f64 {
    return @sqrt(x);
}

pub fn copysign(x: f64, sign: f64) f64 {
    return std.math.copysign(x, sign);
}

pub fn log2(x: f64) f64 {
    return @log2(x);
}

pub fn exp(x: f64) f64 {
    return @exp(x);
}

pub fn log(x: f64) f64 {
    return @log(x);
}

pub fn sin(x: f64) f64 {
    return @sin(x);
}

pub fn cos(x: f64) f64 {
    return @cos(x);
}

pub fn pow(base: f64, power: f64) f64 {
    return std.math.pow(f64, base, power);
}

/// The shortest decimal of a finite `x`, with trailing zeros moved into the
/// exponent: its digits in the low 64 bits, and its exponent's in the high.
pub fn shortest_bits(x: f64) u128 {
    if (x == 0) return 0;
    const d = rig.fp.shortest(x);
    const e: i64 = d.e;
    return @as(u128, @as(u64, @bitCast(e))) << 64 | d.m;
}
