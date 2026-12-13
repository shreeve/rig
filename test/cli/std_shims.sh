# The standard library's Zig-backed declarations: each is checked at
# Zig compile time against the type its Rig signature lowers to, and
# the checker rejects the ones it could not trust. `RIG_STD` stands in
# for the embedded library.
# builds: shared
source "$ROOT/test/cli/_lib.sh"

mkdir lib
printf 'use std.half\n\nsub main()\n  print(half.half(8))\n' >main.rig
printf 'pub fn half(x: i64) i64 {\n    return @divTrunc(x, 2);\n}\n' >lib/half.zig

# The checker rejects a Zig-backed function with a compile-time value
# or a bound, a fallible one in a module that declares no error set, a
# generic one that can fail, and a Zig file that is missing or not a
# plain name. A bare type parameter it takes (`same`).
cat >lib/half.rig <<'EOF2'
extern zig "half.zig"
  pub fun half(x: Int) -> Int
  pub fun sized[n: Int](x: Int) -> Int
  pub fun parse(s: ?String) -> Int!
  pub sub save(s: ?String)!
  pub fun same[T](x: T) -> T
  pub fun maybe[T](x: ?T) -> Int!
  pub fun bound[T: Eq](x: ?T) -> Bool
EOF2
out=$(RIG_STD="$PWD/lib" "$RIG" check main.rig 2>&1); expect_rc $? 1 "untrusted signatures"
expect_has "$out" "half.rig:3:17: error: a Zig-backed function takes only type parameters, each a bare name: write \`sized\` in Rig" "compile-time value"
expect_has "$out" "half.rig:8:17: error: a Zig-backed function takes only type parameters, each a bare name: write \`bound\` in Rig" "bound"
expect_has "$out" "half.rig:7:11: error: a Zig-backed function with type parameters cannot fail: write \`maybe\` in Rig" "generic fallible"
grep -qF "half.rig:6:" <<<"$out" && fail "generic: a bare type parameter is rejected: $out"
expect_has "$out" "half.rig:4:11: error: \`parse\` can fail, so its module must declare the errors its Zig function returns: add an error set, \`error Name\`" "fallible fun"
expect_has "$out" "half.rig:5:11: error: \`save\` can fail, so its module must declare the errors" "fallible sub"
printf 'extern zig "../half.zig"\n  pub fun half(x: Int) -> Int\n' >lib/half.rig
out=$(RIG_STD="$PWD/lib" "$RIG" check main.rig 2>&1); expect_rc $? 1 "path"
expect_has "$out" "half.rig:1:12: error: \`extern zig\` names a Zig file of the standard library, \`name.zig\`" "path"
printf 'extern zig "gone.zig"\n  pub fun half(x: Int) -> Int\n' >lib/half.rig
out=$(RIG_STD="$PWD/lib" "$RIG" check main.rig 2>&1); expect_rc $? 1 "missing"
expect_has "$out" "half.rig:1:12: error: the standard library has no Zig file \`gone.zig\`" "missing"

# A fallible Zig-backed function fails with the errors of its module's
# error sets, which its Zig function names as the emitter does:
# `error.@"std.half.Odd.odd"`. The failure is an ordinary Rig error: it
# propagates, is caught, compared, and matched, and the function is a
# value of its Rig type. Beside it, a shim that cannot fail, whose
# function has the type its Rig signature lowers to, builds and runs,
# and so does a generic one, whose Zig function takes the type first.
cat >lib/half.rig <<'EOF2'
pub error Odd
  odd

error Unused
  never

extern zig "half.zig"
  pub fun half(x: Int) -> Int!
  pub sub even(x: Int)!
  pub fun third(x: Int) -> Int
  pub fun first[T](a: T, b: T) -> T
EOF2
cat >lib/half.zig <<'EOF2'
const Odd = error{@"std.half.Odd.odd"};

pub fn first(comptime T: type, a: T, b: T) T {
    _ = b;
    return a;
}

pub fn third(x: i64) i64 {
    return @divTrunc(x, 3);
}

pub fn half(x: i64) Odd!i64 {
    if (@rem(x, 2) != 0) return error.@"std.half.Odd.odd";
    return @divTrunc(x, 2);
}

pub fn even(x: i64) Odd!void {
    _ = try half(x);
}
EOF2
cat >main.rig <<'EOF2'
use std.half

fun twice(f: ?fun(Int) -> Int!, x: Int) -> Int!
  f(f(x)!)!

sub main()!
  print(half.half(8)!, twice(half.half, 12)!)
  n = half.half(7) catch |e|
    print(e, e matches half.Odd.odd)
    -1
  half.even(3) catch |e|
    match e
      half.Odd.odd => print("odd", n)
      _ => print("other")
  half.even(4)!
  print(half.third(9), half.first(5, 6), half.first(1.5, 2.5))
  print(twice(half.half, 6)!)
EOF2
out=$(RIG_STD="$PWD/lib" rig run main.rig 2>&1); expect_rc $? 1 "fallible shim: $out"
expect_eq "$out" $'4 3\nOdd.odd true\nodd -1\n3 5 1.5\nerror: Odd.odd\n  main.rig:4:3 in twice\n  main.rig:17:9 in main' "fallible shim"

# A shim whose function's type differs from what its Rig signature
# lowers to fails the build, naming the declaration, so the program does
# not run (exit status 125); and a fallible one's Zig function must name
# the errors it returns, each an error of the module's error sets. Zig
# reports each in one build.
cat >lib/half.rig <<'EOF2'
pub error Odd
  odd

extern zig "half.zig"
  pub fun narrow(x: Int) -> Int
  pub fun oops(x: Int) -> Int!
  pub fun any(x: Int) -> Int!
  pub fun sure(x: Int) -> Int!
EOF2
cat >lib/half.zig <<'EOF2'
pub fn narrow(x: i32) i64 {
    return @divTrunc(x, 2);
}
pub fn oops(x: i64) error{Oops}!i64 {
    return if (x == 0) error.Oops else x;
}
pub fn any(x: i64) anyerror!i64 {
    return x;
}
pub fn sure(x: i64) i64 {
    return x;
}
EOF2
printf 'use std.half\n\nsub main()!\n  print(half.narrow(8), half.oops(8)!, half.any(8)!, half.sure(8)!)\n' >main.rig
out=$(RIG_STD="$PWD/lib" rig run main.rig 2>&1); expect_rc $? 125 "broken shims"
expect_has "$out" "rig: the program did not run" "broken shims"
expect_has "$out" "rig: the Zig function of \`std.half.narrow\` has type fn (i32) i64, but its Rig signature lowers to fn (i64) i64" "mismatched shim"
expect_has "$out" "rig: the Zig function of \`std.half.oops\` returns \`error.Oops\`, which is not an error of module \`std.half\`" "undeclared error"
expect_has "$out" "rig: the Zig function of \`std.half.any\` returns \`anyerror\`; it must name the errors it returns" "anyerror"
expect_has "$out" "rig: the Zig function of \`std.half.sure\` has type fn (i64) i64, but its Rig signature lowers to fn (i64) E!i64, for an error set E of module \`std.half\`" "cannot fail"
exit 0
