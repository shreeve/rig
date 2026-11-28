//! The compiler's stable sort. `std.mem.sort` is a block sort, which
//! sorts in place with no buffer and is written again, about 7,000 LLVM
//! instructions, for each element type and order it is given; this one
//! merges through a buffer and is a few hundred. Both are stable, so
//! both put the same items in the same order.

const std = @import("std");

/// The length of the runs sorted by insertion before they are merged.
const run = 16;

/// Sort `items` by `lessThan`, keeping items neither is less than in
/// the order they were in. A slice longer than one run is merged through
/// a buffer of its length from `a`.
pub fn sort(
    comptime T: type,
    a: std.mem.Allocator,
    items: []T,
    context: anytype,
    comptime lessThan: fn (@TypeOf(context), T, T) bool,
) std.mem.Allocator.Error!void {
    var lo: usize = 0;
    while (lo < items.len) : (lo += run) insert(T, items[lo..@min(lo + run, items.len)], context, lessThan);
    if (items.len <= run) return;
    const buffer = try a.alloc(T, items.len);
    defer a.free(buffer);
    var from = items;
    var to = buffer;
    var width: usize = run;
    while (width < items.len) : (width *= 2) {
        lo = 0;
        while (lo < items.len) : (lo += 2 * width) {
            const mid = @min(lo + width, items.len);
            const hi = @min(lo + 2 * width, items.len);
            merge(T, from[lo..mid], from[mid..hi], to[lo..hi], context, lessThan);
        }
        std.mem.swap([]T, &from, &to);
    }
    if (from.ptr != items.ptr) @memcpy(items, from);
}

fn insert(comptime T: type, items: []T, context: anytype, comptime lessThan: fn (@TypeOf(context), T, T) bool) void {
    var i: usize = 1;
    while (i < items.len) : (i += 1) {
        const x = items[i];
        var j = i;
        while (j > 0 and lessThan(context, x, items[j - 1])) : (j -= 1) items[j] = items[j - 1];
        items[j] = x;
    }
}

/// Merge the sorted `left` and `right` into `out`, taking from `left`
/// first where neither is less, which keeps the sort stable.
fn merge(comptime T: type, left: []const T, right: []const T, out: []T, context: anytype, comptime lessThan: fn (@TypeOf(context), T, T) bool) void {
    var i: usize = 0;
    var j: usize = 0;
    var k: usize = 0;
    while (i < left.len and j < right.len) : (k += 1) {
        if (lessThan(context, right[j], left[i])) {
            out[k] = right[j];
            j += 1;
        } else {
            out[k] = left[i];
            i += 1;
        }
    }
    @memcpy(out[k..][0 .. left.len - i], left[i..]);
    k += left.len - i;
    @memcpy(out[k..][0 .. right.len - j], right[j..]);
}

test "sort is stable and agrees with std.mem.sort" {
    const Pair = struct { key: u8, at: u32 };
    const by_key = struct {
        fn less(_: void, x: Pair, y: Pair) bool {
            return x.key < y.key;
        }
    }.less;
    var prng = std.Random.DefaultPrng.init(1);
    const r = prng.random();
    for ([_]usize{ 0, 1, 2, 15, 16, 17, 31, 32, 33, 100, 257, 1000 }) |n| {
        const mine = try std.testing.allocator.alloc(Pair, n);
        defer std.testing.allocator.free(mine);
        const theirs = try std.testing.allocator.alloc(Pair, n);
        defer std.testing.allocator.free(theirs);
        for (mine, 0..) |*p, i| p.* = .{ .key = r.intRangeAtMost(u8, 0, 9), .at = @intCast(i) };
        @memcpy(theirs, mine);
        try sort(Pair, std.testing.allocator, mine, {}, by_key);
        std.mem.sort(Pair, theirs, {}, by_key);
        try std.testing.expectEqualSlices(Pair, theirs, mine);
    }
}
