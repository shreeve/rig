const std = @import("std");
const rig = @import("rig/runtime.zig");

pub const Small = packed struct(u64) {
    a: i64,
    pub const __rig_name = .{ .module = "", .name = .{ "Small" } };
    pub const __rig_repr: rig.Repr = .{ .drops = false, .copied = true, .word_sized = true };
};

pub const Large = struct {
    a: i64,
    b: i64,
    c: i64,
    d: i64,
    e: i64,
    f: i64,
    g: i64,
    h: i64,
    pub const __rig_name = .{ .module = "", .name = .{ "Large" } };
    pub const __rig_repr: rig.Repr = .{ .drops = false, .copied = false };
};

pub const A4 = [4]i64;

pub const SV = rig.ApiView(__rig_table_Shape, .read, "");

pub const VO = struct {
    s: []const u8,
    n: i64,
    pub const __rig_name = .{ .module = "", .name = .{ "VO" } };
    pub const __rig_repr: rig.Repr = .{ .drops = false, .copied = false };
};

pub const __rig_table_Shape = struct {
    area: *const fn (rig.ErasedRead) f64,
    __rig_print: rig.ErasedPrint,
    __rig_drop: rig.ErasedDrop,
    __rig_clone: rig.ErasedClone,
    __rig_weak: rig.ErasedWeak,
    __rig_weak_drop: rig.ErasedWeak,
    __rig_upgrade: rig.ErasedUpgrade,

    pub const __rig_name = .{ .module = "", .name = "Shape" };
};

pub fn __rig_table_Shape_of(comptime __rig_T: type, comptime __rig_W: type, comptime __rig_H: rig.ApiHolding) *const __rig_table_Shape {
    return &struct {
        const __rig_table: __rig_table_Shape = .{ .area = __rig_entry_area, .__rig_print = rig.printErased(__rig_T), .__rig_drop = rig.dropErased(__rig_T, __rig_H), .__rig_clone = rig.cloneErased(__rig_T, __rig_H), .__rig_weak = rig.weakErased(__rig_T, __rig_H), .__rig_weak_drop = rig.weakDropErased(__rig_T, __rig_H), .__rig_upgrade = rig.upgradeErased(__rig_T, __rig_H) };
        fn __rig_entry_area(__rig_ptr: rig.ErasedRead) f64 {
            const __rig_p = rig.erasedSelf(*const __rig_T, __rig_ptr);
            return __rig_W.area(rig.selfArg(__rig_W.area, __rig_p));
        }
    }.__rig_table;
}


pub const Sq = struct {
    side: f64,
    pub const __rig_name = .{ .module = "", .name = .{ "Sq" } };
    pub const __rig_repr: rig.Repr = .{ .drops = false, .copied = false };

    pub inline fn area(__rig_in_self: *const Sq) f64 {
        const self = rig.rt(__rig_in_self);
        return self.side * self.side;
    }
};

pub inline fn mkL(__rig_in_n: i64) Large {
    const n = rig.rt(__rig_in_n);
    return Large{ .a = n, .b = n, .c = n, .d = n, .e = n, .f = n, .g = n, .h = n + 100 };
}

pub inline fn ox(__rig_in_n: i64) ?i64 {
    const n = rig.rt(__rig_in_n);
    return n;
}

pub inline fn ol(__rig_in_n: i64) rig.Opt(Large) {
    const n = rig.rt(__rig_in_n);
    return rig.pack(rig.Opt(Large), rig.rt(mkL(n)));
}

pub inline fn mk(__rig_in_n: i64) rig.Mask(32) {
    const n = rig.rt(__rig_in_n);
    const w = rig.rt(@as(@Vector(32, i64), @splat(n)));
    return rig.mask(w == rig.rt(@as(@Vector(32, i64), @splat(11))));
}

pub noinline fn la(comptime T: type, xs: rig.ReadView([3]T), d: i64) rig.ReadView(T) {
    @setEvalBranchQuota(rig.eval_quota);
    if (d > 0) {
        return la(T, xs, d - 1);
    }
    var n: i64 = 0;
    for (xs) |*x| {
        if (n == 1) {
            return rig.readView(x);
        }
        n += 1;
    }
    return rig.readView(&xs[0]);
}

pub noinline fn ll(comptime T: type, xs: *const rig.List(T), d: i64) rig.ReadView(T) {
    @setEvalBranchQuota(rig.eval_quota);
    if (d > 0) {
        return ll(T, xs, d - 1);
    }
    var n: i64 = 0;
    for (xs.*.items()) |*x| {
        if (n == 1) {
            return rig.readView(x);
        }
        n += 1;
    }
    return rig.readView(&xs.*.constSlot(0).*);
}

pub noinline fn ls(comptime T: type, xs: rig.ReadView([3]T), d: i64) rig.ReadView(T) {
    @setEvalBranchQuota(rig.eval_quota);
    if (d > 0) {
        return ls(T, xs, d - 1);
    }
    var n: i64 = 0;
    for (rig.slice(xs, 0, null)) |*x| {
        if (n == 1) {
            return rig.readView(x);
        }
        n += 1;
    }
    return rig.readView(&xs[0]);
}

pub noinline fn lsp(comptime T: type, xs: []const T, d: i64) rig.ReadView(T) {
    @setEvalBranchQuota(rig.eval_quota);
    if (d > 0) {
        return lsp(T, xs, d - 1);
    }
    var n: i64 = 0;
    for (xs) |*x| {
        if (n == 1) {
            return rig.readView(x);
        }
        n += 1;
    }
    return rig.readView(&rig.elemPtr(xs, 0).*);
}

pub noinline fn ix(comptime T: type, xs: rig.ReadView([3]T)) rig.ReadView(T) {
    @setEvalBranchQuota(rig.eval_quota);
    return rig.readView(&xs[1]);
}

pub noinline fn clobber(n: i64) i64 {
    @setEvalBranchQuota(rig.eval_quota);
    const buf = [_]i64{ n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n };
    var s: i64 = 0;
    for (buf) |v| {
        s += v;
    }
    return s + @as(i64, if (n > 0) clobber(n - 1) else 0);
}

pub const panic = rig.panic;
pub const std_options = rig.std_options;

pub fn main(__rig_init: std.process.Init.Minimal) void {
    rig.onOwnStack(__rig_run_main, .{__rig_init});
}

fn __rig_run_main(__rig_init: std.process.Init.Minimal) void {
    @setEvalBranchQuota(rig.eval_quota);
    rig.start(__rig_init);
    defer rig.finish();
    var t0 = rig.String.of(.{ "s10" });
    defer rig.drop(&t0);
    var t1 = rig.String.of(.{ "s11" });
    defer rig.drop(&t1);
    var t2 = rig.String.of(.{ "s12" });
    defer rig.drop(&t2);
    var q0 = Sq{ .side = @as(f64, 10.0) }; _ = &q0;
    var q1 = Sq{ .side = @as(f64, 11.0) }; _ = &q1;
    var q2 = Sq{ .side = @as(f64, 12.0) }; _ = &q2;
    const a: [3]Large = [_]Large{ rig.rt(mkL(10)), rig.rt(mkL(11)), rig.rt(mkL(12)) };
    var l = rig.List(Large).empty;
    defer rig.drop(&l);
    l.push(a[0]);
    l.push(a[1]);
    l.push(a[2]);
    const va = la(Large, &a, 3);
    const vl = ll(Large, &l, 3);
    const vs = ls(Large, &a, 3);
    const vp = lsp(Large, rig.slice(&a, 0, null), 3);
    const vi = ix(Large, &a);
    const k: i64 = clobber(20);
    rig.print(.{ "Large", " ", k, "\n" });
    rig.print(.{ va.a, " ", va.h, "\n" });
    rig.print(.{ vl.a, " ", vl.h, "\n" });
    rig.print(.{ vs.a, " ", vs.h, "\n" });
    rig.print(.{ vp.a, " ", vp.h, "\n" });
    rig.print(.{ vi.a, " ", vi.h, "\n" });
    rig.print(.{ (q0.side + q1.side) + q2.side, " ", &t0, " ", &t1, " ", &t2, "\n" });
}

pub const __rig_impl_Shape_Sq = struct {
    pub const area = Sq.area;
};

pub const __rig_sites_of = .{ };
note: the package (every module and the runtime, rig/runtime.zig) is in /private/tmp/claude-501/s/323570147689/scratchpad/sw/out
