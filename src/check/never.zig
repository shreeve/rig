//! Typecheck's forms that never return: where `panic` may stand.

const std = @import("std");
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const sema = @import("../sema.zig");
const Sexp = parser.Sexp;
const ir = parser.ir;
const TypeId = sema.TypeId;
const Error = std.mem.Allocator.Error;
const Checker = @import("../typecheck.zig").Checker;
const CompatCheck = @import("compat.zig");
const StdFormCheck = @import("stdforms.zig");

/// Where a `panic` stands (`placePanics`).
pub const PanicPlace = enum {
    /// A statement, or a branch's value: allowed.
    statement,
    /// Where a value is needed.
    value,
    /// In a `defer` or `errdefer`.
    deferred,
};

/// `panic(a, b, ...)`: a message, written as `print` writes it, and
/// the end of the program, so it gives no value. It stands where
/// `placePanics` allows it.
pub fn checkPanic(self: *Checker, e: Sexp) Error!TypeId {
    const args = ir.Panic.args(e);
    const place = self.panic_places.get(CompatCheck.nodeId(e)) orelse .value;
    switch (place) {
        .statement => {},
        .value => try self.errAt(e, "`panic` ends the program and gives no value, so it stands as a statement or as a branch's value", .{}),
        .deferred => try self.errAt(e, "`panic` cannot stand in deferred code, which runs as its scope ends; check before the scope ends instead", .{}),
    }
    if (args.len == 0) try self.errAt(e, "`panic` needs a message: say what went wrong", .{});
    try StdFormCheck.checkFormatArgs(self, args, "`panic`", "print");
    // A misplaced `panic` is poison, so what uses it reports nothing more.
    return if (place == .statement) self.t().noreturn_id else self.t().invalid_id;
}

/// Record where each `panic` under `e` stands, `e` standing at
/// `place`, by a positive list: a block's statement, the value of an
/// `if` or `match` branch, the right side of `??`, and the tail of a
/// `catch` handler stand as statements, and a body is a block.
/// Everything else needs a value. Deferred code keeps `deferred`.
pub fn placePanics(self: *Checker, e: Sexp, place: PanicPlace) Error!void {
    const kind = e.kind() orelse return;
    const stmt: PanicPlace = if (place == .deferred) .deferred else .statement;
    const value: PanicPlace = if (place == .deferred) .deferred else .value;
    switch (kind) {
        .panic => {
            try self.panic_places.put(self.ctx.allocator, CompatCheck.nodeId(e), place);
            for (ir.Panic.args(e)) |a| try placePanics(self, a, value);
        },
        .block => for (ir.Block.stmts(e)) |s| try placePanics(self, s, stmt),
        .@"if" => {
            try placePanics(self, ir.If.cond(e), value);
            try placePanics(self, ir.If.then(e), stmt);
            try placePanics(self, ir.If.@"else"(e), stmt);
        },
        .match => {
            try placePanics(self, ir.Match.subject(e), value);
            for (ir.Match.arms(e)) |arm| {
                try placePanics(self, ir.Arm.pattern(arm), value);
                try placePanics(self, ir.Arm.guard(arm), value);
                try placePanics(self, ir.Arm.body(arm), stmt);
            }
        },
        .@"??" => {
            try placePanics(self, ir.@"??".left(e), value);
            try placePanics(self, ir.@"??".right(e), stmt);
        },
        .@"catch" => {
            try placePanics(self, ir.Catch.value(e), value);
            try placePanics(self, ir.Catch.handler(e), stmt);
        },
        .labeled => try placePanics(self, ir.Labeled.stmt(e), place),
        .@"defer", .@"errdefer" => try placePanics(self, ir.get(e, .body), .deferred),
        .fun, .sub, .drop_decl, .@"test", .lambda => {
            const body = ir.get(e, .body);
            for (rig.children(e)) |c| try placePanics(self, c, if (CompatCheck.sameNode(c, body)) .statement else .value);
        },
        else => for (rig.children(e)) |c| try placePanics(self, c, value),
    }
}
