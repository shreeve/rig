import sys
p=sys.argv[1]; s=open(p).read()
a='    pub const Start = std.Io.Timestamp;\n'; b='        return std.Io.Clock.awake.now(t.io);\n'
assert s.count(a)==1 and s.count(b)==1
s=s.replace(a,'''    pub const Start = struct {
        n: i96,
        const Gap = struct { nanoseconds: i96 };
        pub fn durationTo(x: Start, y: Start) Gap {
            return .{ .nanoseconds = y.n - x.n };
        }
    };
    extern "c" fn proc_pid_rusage(pid: c_int, flavor: c_int, buffer: *[64]u64) c_int;
    extern "c" fn getpid() c_int;
''').replace(b,'''        _ = t;
        var u: [64]u64 = @splat(0);
        if (proc_pid_rusage(getpid(), 4, &u) != 0) @panic("proc_pid_rusage");
        return .{ .n = u[INDEX] };
'''.replace('INDEX','31'))
open(p,'w').write(s)
