//! Compiled by `zig build test` against the compiler's sources as a plain
//! build has them (`self_check` off), whatever the build around it is: the
//! read-view projection is on at compile time, so its off mode, kept in a
//! self-check build for `tools/emit-equal`, is not in the binary.

const rig = @import("rig_plain");

comptime {
    if (rig.sema.projection_can_be_off) @compileError("a plain build can turn the read-view projection off");
    if (!rig.sema.projection()) @compileError("the read-view projection is off in a plain build");
    if (@TypeOf(rig.sema.projection_off) != void) @compileError("a plain build holds a switch for the read-view projection");
}

test "a plain build has no switch for the read-view projection" {}
