//! rig-oracle: the reference ownership checker, run by the test suite
//! beside the compiler's own (`src/ownership.zig`).
//!
//!   rig-oracle [options] PROGRAM...      PROGRAM is `path` or `name=path`
//!
//!   --list FILE       read more programs from FILE, one `name<TAB>path` a line
//!   --allow FILE      the classified differences (test/oracle/differences)
//!   --rejects FILE    the oracle's own rejections (test/oracle/rejections)
//!   --coverage FILE   what each set must decide, a line each, with --stats:
//!                     `set count`, the fewest functions, or, for a set
//!                     whose programs change on their own, `set unknown
//!                     count of total`, the most it leaves undecided of
//!                     about that many
//!   --set NAME        the set these programs are, for --coverage
//!   --explain FN      print the lowered core of every function named FN
//!   --stats           count the reasons the oracle abstains
//!   --sema            also decide the functions of a module whose
//!                     semantic checks failed (prod=sema), as a probe;
//!                     they count toward nothing
//!   --std             decide the functions of the std modules a program
//!                     uses, in place of its own
//!   --inside FILE=TEXT
//!                     decide the functions of the std module FILE alone,
//!                     std read from its directory, with those of TEXT after:
//!                     calls there make instances of its generics, each
//!                     written out in the module
//!   --drivers STD=DIR
//!                     so decide every std module the program uses, std
//!                     read from STD: DIR/NAME.rig is the text for std.NAME,
//!                     and a generic of std that no text reaches fails
//!   --joined          print the one text a program's modules are read as
//!                     (instances.zig), and check nothing
//!   -v                print every function's verdicts
//!   --lambda          print each program as λRig's forms, for lrig
//!                     (lambda.zig; test/cli/agree.sh), and check nothing
//!
//! For each program it loads and checks the program as `rig check` does,
//! which gives production's verdict per function: rejected when the
//! ownership checker reported an error inside the function, accepted
//! otherwise, skipped when sema found errors in the module, whether they
//! stopped it or, as resolved copy bounds do, let ownership run beside
//! them (the program is rejected either way). It then lowers
//! every function of the program's own modules to the core (lower.zig)
//! and checks it (flow.zig), which accepts, rejects, or abstains. Each
//! function both decide differently is a difference. One the compiler
//! accepts and the oracle rejects always fails the run: it may be a
//! soundness hole. One the compiler rejects and the oracle accepts
//! fails too unless the allowlist lists it with its class (`STRICTER`).
//! The run also fails on a stale allowlist entry (`FIXED`), and on fewer
//! decided functions than the set's floor, on more undecided ones than its
//! ceiling, or on a set that has neither: a reference checker that stops
//! deciding would find no difference.
//!
//! A function that makes instances of generic code is decided with them:
//! each is written out at its types and checked as an ordinary function
//! (instances.zig), and a refused one refuses the function that makes it.
//! An instance that can't be written, or whose written form the oracle
//! abstains on, is undecided; then the function gets the verdict its own
//! body gives by the older rules for calls of generic code, or none, and
//! never one that says its instances were checked: `-v` prints an accept
//! of that kind as `incomplete`, and the totals count it apart, with a
//! floor of its own for those decided whole. The run prints how many
//! instances were checked and how many not (`instances SET:`), with
//! `--stats` by reason, and with `-v` at each program.
//!
//! What a run does not decide it counts, on its last line (`not judged
//! SET:`): the functions of modules with type errors, compile-time
//! functions, which run in the checker, and the values of a module's own
//! names, computed there too. std's functions have runs of their own
//! (`--std`, `--inside`, `--drivers`).
//!
//! With `--rejects`, the run also fails where the oracle's own rejections
//! change: a listed function the oracle decides and no longer rejects
//! (`LOST`: the reference checker was weakened, whatever the compiler
//! decides), and a rejection not listed (`UNLISTED`: add it, so that
//! losing it later fails too). Each line of the file is
//! `program function`.
//!
//! A program may also state the oracle's own verdicts, one a line, which
//! every run checks, whatever the compiler decides:
//!
//!   # oracle: FUNCTION accept
//!   # oracle: FUNCTION reject RULE
//!   # oracle: FUNCTION unknown
//!   # oracle: FUNCTION incomplete
//!
//! (`incomplete` pins an accept with an instance undecided, `unknown` an abstention the oracle is known to make, such as a
//! call through a method of a handle.)
//!
//! A verdict that differs, or no verdict, fails the run: these are the
//! oracle's own tests, one shape each. The oracle reads only the IR,
//! symbols, and types; it never
//! reads the compiler's ownership classifications (see the lint in test/rig.rip).

const std = @import("std");
const lib = @import("rig_lib");
const lower = @import("lower.zig");
const flow = @import("flow.zig");
const core = @import("core.zig");
const lambda = @import("lambda.zig");
const instances = @import("instances.zig");

const modules = lib.modules;
const sema = lib.sema;
const parser = lib.parser;
const diag = lib.diag;
const ir = parser.ir;
const Sexp = parser.Sexp;

pub const Verdict = union(enum) {
    accept,
    reject: core.Finding,
    unknown: []const u8,
};

const Prod = enum { accept, reject, sema };

/// One function body: a `fun`, `sub`, method, `drop` body, or `test`.
pub const Unit = struct {
    name: []const u8,
    decl: Sexp,
    /// The struct or enum whose member it is, or `.nil`.
    owner: Sexp = .nil,
    /// A member of a generic type.
    generic_owner: bool = false,
    /// Parameters its `from` names as declared, which the front end has no
    /// room for in an instance's written form (`instances.Form.not_from`).
    from_too: []const []const u8 = &.{},
    /// Leave out each test of only a gone view's tag, whose refusal is in
    /// question, and check the rest: no accept (`instances.tagsOut`).
    tags_out: bool = false,
};

const Allowed = struct { direction: []const u8, class: []const u8, used: bool = false };

/// The oracle's rejections a run must keep (`--rejects`).
const Rejects = std.StringHashMapUnmanaged(void);

/// How often each reason was given.
const Reasons = std.StringHashMapUnmanaged(u32);

fn tally(keep: std.mem.Allocator, reasons: *Reasons, why: []const u8) !void {
    const gop = try reasons.getOrPut(keep, why);
    if (!gop.found_existing) {
        gop.key_ptr.* = try keep.dupe(u8, why);
        gop.value_ptr.* = 0;
    }
    gop.value_ptr.* += 1;
}

const Options = struct {
    std_bodies: bool = false,
    joined: bool = false,
    /// `--inside`: the module's file, and the text read after its own.
    inside: ?[]const u8 = null,
    inside_text: []const u8 = "",
    /// `--drivers`: the directory of the texts for std's modules.
    drivers: ?[]const u8 = null,
    allow: ?[]const u8 = null,
    rejects: ?[]const u8 = null,
    coverage: ?[]const u8 = null,
    set: []const u8 = "",
    explain: ?[]const u8 = null,
    stats: bool = false,
    verbose: bool = false,
    sema: bool = false,
    lambda: bool = false,
};

const Totals = struct {
    /// What `countUnjudged` counts, and the functions of a module with type
    /// errors.
    compile_time: u32 = 0,
    values: u32 = 0,
    untyped: u32 = 0,
    unparsed: u32 = 0,
    /// Functions accepted though an instance they reach is undecided
    /// (`olderRules`).
    older: u32 = 0,
    programs: u32 = 0,
    functions: u32 = 0,
    checked: u32 = 0,
    accepted: u32 = 0,
    rejected: u32 = 0,
    unknown: u32 = 0,
    differences: u32 = 0,
    allowed: u32 = 0,
    failures: u32 = 0,
    /// Generic instances checked with their types written out, and those
    /// that can't be written, which decide nothing.
    instances: u32 = 0,
    unwritten: u32 = 0,
};

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var opts: Options = .{};
    var programs: std.ArrayList([2][]const u8) = .empty;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a: []const u8 = args[i];
        const needs_value = std.mem.eql(u8, a, "--list") or std.mem.eql(u8, a, "--allow") or std.mem.eql(u8, a, "--rejects") or
            std.mem.eql(u8, a, "--coverage") or std.mem.eql(u8, a, "--set") or std.mem.eql(u8, a, "--explain") or std.mem.eql(u8, a, "--inside") or std.mem.eql(u8, a, "--drivers");
        if (needs_value) {
            i += 1;
            if (i >= args.len) return usage(io, "missing value after an option");
            const v: []const u8 = args[i];
            if (std.mem.eql(u8, a, "--list")) {
                const text = try std.Io.Dir.cwd().readFileAlloc(io, v, arena, .limited(64 << 20));
                var lines = std.mem.tokenizeScalar(u8, text, '\n');
                while (lines.next()) |line| {
                    const tab = std.mem.findScalar(u8, line, '\t') orelse {
                        try programs.append(arena, .{ line, line });
                        continue;
                    };
                    try programs.append(arena, .{ line[0..tab], line[tab + 1 ..] });
                }
            } else if (std.mem.eql(u8, a, "--allow")) opts.allow = v else if (std.mem.eql(u8, a, "--rejects")) opts.rejects = v else if (std.mem.eql(u8, a, "--coverage")) opts.coverage = v else if (std.mem.eql(u8, a, "--set")) opts.set = v else if (std.mem.eql(u8, a, "--drivers")) {
                const eq = std.mem.findScalar(u8, v, '=') orelse return usage(io, "--drivers needs STD=DIR");
                instances.std_dir = v[0..eq];
                opts.drivers = v[eq + 1 ..];
            } else if (std.mem.eql(u8, a, "--inside")) {
                const eq = std.mem.findScalar(u8, v, '=') orelse return usage(io, "--inside needs FILE=TEXT");
                opts.inside = v[0..eq];
                instances.std_dir = std.fs.path.dirname(v[0..eq]);
                opts.inside_text = try std.Io.Dir.cwd().readFileAlloc(io, v[eq + 1 ..], arena, .limited(16 << 20));
            } else opts.explain = v;
        } else if (std.mem.eql(u8, a, "--stats")) {
            opts.stats = true;
        } else if (std.mem.eql(u8, a, "--sema")) {
            opts.sema = true;
        } else if (std.mem.eql(u8, a, "--joined")) {
            opts.joined = true;
        } else if (std.mem.eql(u8, a, "--std")) {
            opts.std_bodies = true;
        } else if (std.mem.eql(u8, a, "--lambda")) {
            opts.lambda = true;
        } else if (std.mem.eql(u8, a, "-v")) {
            opts.verbose = true;
        } else if (std.mem.startsWith(u8, a, "-")) {
            return usage(io, "unknown option");
        } else if (std.mem.findScalar(u8, a, '=')) |eq| {
            try programs.append(arena, .{ a[0..eq], a[eq + 1 ..] });
        } else {
            try programs.append(arena, .{ a, a });
        }
    }

    if (opts.coverage != null) opts.stats = true;

    var allow: std.StringHashMapUnmanaged(Allowed) = .empty;
    if (opts.allow) |path| try readAllowlist(arena, io, path, &allow);
    var known: instances.Known = .empty;
    if (opts.allow) |path| try readKnown(arena, io, try std.fs.path.join(arena, &.{ std.fs.path.dirname(path) orelse ".", "generic-diff" }), &known);
    var rejects: Rejects = .empty;
    if (opts.rejects) |path| try readRejects(arena, io, path, &rejects);
    var seen_programs: std.StringHashMapUnmanaged(void) = .empty;
    var reasons: Reasons = .empty;
    var unwritten: Reasons = .empty;
    var incomplete: Reasons = .empty;

    var buffer: [8192]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &buffer);
    const out = &stdout.interface;

    var totals: Totals = .{};
    for (programs.items) |prog| {
        try seen_programs.put(arena, prog[0], {});
        var program_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer program_arena.deinit();
        if (opts.lambda) {
            try exportProgram(program_arena.allocator(), io, prog[0], prog[1], out);
            try out.flush();
            continue;
        }
        if (opts.drivers) |dir| {
            for (try stdFiles(arena, io, prog[1])) |file| {
                var o = opts;
                o.inside = file.path;
                o.inside_text = std.Io.Dir.cwd().readFileAlloc(io, try arena.print("{s}/{s}.rig", .{ dir, file.name }), arena, .limited(16 << 20)) catch |err| switch (err) {
                    error.FileNotFound => "",
                    else => |e| return e,
                };
                _ = program_arena.reset(.retain_capacity);
                try checkProgram(program_arena.allocator(), io, prog[0], prog[1], o, &allow, &rejects, &known, &reasons, &unwritten, &incomplete, arena, out, &totals);
            }
        } else try checkProgram(program_arena.allocator(), io, prog[0], prog[1], opts, &allow, &rejects, &known, &reasons, &unwritten, &incomplete, arena, out, &totals);
        try out.flush();
    }

    if (opts.lambda or opts.joined) return 0;

    // An allowlist entry for a program of this run whose difference is gone.
    var it = allow.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.used) continue;
        const key = e.key_ptr.*;
        const sep = std.mem.findScalar(u8, key, 0).?;
        if (!seen_programs.contains(key[0..sep])) continue;
        try out.print("FIXED {s} {s}: the allowlisted difference is gone; remove it from the allowlist\n", .{ key[0..sep], key[sep + 1 ..] });
        totals.failures += 1;
    }

    if (opts.stats) {
        try printReasons(arena, out, "abstentions", &reasons);
        try printReasons(arena, out, "instances undecided", &unwritten);
        try printReasons(arena, out, "accepted with an instance undecided", &incomplete);
    }

    const decided = totals.accepted + totals.rejected;
    try out.print("oracle{s}{s}: {d} programs, {d} functions checked by ownership, {d} decided ({d} accepted, {d} rejected), {d} accepted with an instance undecided, {d} unknown; {d} differences, {d} allowlisted\n", .{
        if (opts.set.len > 0) " " else "", opts.set, totals.programs, totals.checked, decided, totals.accepted, totals.rejected, totals.older, totals.unknown, totals.differences, totals.allowed,
    });
    try out.print("instances{s}{s}: {d} checked with their types written out, {d} undecided\n", .{ if (opts.set.len > 0) " " else "", opts.set, totals.instances, totals.unwritten });
    try out.print("not judged{s}{s}: {d} functions of modules with type errors, {d} compile-time functions, {d} values of a module's names, {d} modules that do not parse\n", .{ if (opts.set.len > 0) " " else "", opts.set, totals.untyped, totals.compile_time, totals.values, totals.unparsed });
    if (opts.coverage) |path| {
        // A set whose undecided functions are listed by reason: one more of
        // a reason fails, though another reason has one fewer.
        const listed = try readReasons(arena, io, path, opts.set);
        if (listed.count() > 0) for (try byCount(arena, &reasons)) |x| {
            const most = listed.get(x[0]) orelse 0;
            if (x[1] <= most) continue;
            try out.print("FAIL coverage: {d} functions of `{s}` undecided for `{s}`, above the {d} recorded in {s}\n", .{ x[1], opts.set, x[0], most, path });
            totals.failures += 1;
        };
        // What is decided, those accepts among it that rest on an undecided
        // instance; and `SET.whole`, what is decided with every instance.
        for ([_]struct { []const u8, u32, u32 }{ .{ "", decided + totals.older, totals.unknown }, .{ ".whole", decided, totals.unknown + totals.older } }) |x| {
            const set = try std.mem.concat(arena, u8, &.{ opts.set, x[0] });
            const most = try commonest(arena, if (x[0].len > 0 and totals.older > totals.unknown) &incomplete else &reasons);
            if (try readCoverage(arena, io, path, set)) |bound| switch (bound) {
                .floor => |floor| if (x[1] < floor) {
                    try out.print("FAIL coverage: {d} decided functions, below the floor of {d} for `{s}` in {s}; {d} undecided, most for: {s}\n", .{ x[1], floor, set, path, x[2], most });
                    totals.failures += 1;
                } else if (x[1] > floor) {
                    try out.print("RAISE coverage: {d} decided functions, above the floor of {d} for `{s}`: raise it in {s}\n", .{ x[1], floor, set, path });
                },
                .ceiling => |c| {
                    if (x[2] > c.unknown) {
                        try out.print("FAIL coverage: {d} undecided functions, above the ceiling of {d} for `{s}` in {s}, most for: {s}\n", .{ x[2], c.unknown, set, path, most });
                        totals.failures += 1;
                    } else if (x[2] < c.unknown) {
                        try out.print("LOWER coverage: {d} undecided functions, below the ceiling of {d} for `{s}`: lower it in {s}\n", .{ x[2], c.unknown, set, path });
                    }
                    if (@as(u64, totals.checked) * 10 < @as(u64, c.total) * 9) {
                        try out.print("FAIL coverage: {d} functions seen, under 90% of the {d} recorded for `{s}` in {s}\n", .{ totals.checked, c.total, set, path });
                        totals.failures += 1;
                    }
                },
            } else if (x[0].len == 0 or totals.older > 0) {
                try out.print("FAIL coverage: no floor for `{s}` in {s}\n", .{ set, path });
                totals.failures += 1;
            }
        }
    }
    try out.flush();
    return if (totals.failures > 0) 1 else 0;
}

/// The three commonest of `reasons`, each with its count.
fn commonest(a: std.mem.Allocator, reasons: *const Reasons) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for ((try byCount(a, reasons))[0..@min(3, reasons.count())], 0..) |r, i| try text.print(a, "{s}{s} ({d})", .{ if (i > 0) ", " else "", r[0], r[1] });
    return text.items;
}

const Row = struct { []const u8, u32 };

fn byCount(a: std.mem.Allocator, reasons: *const Reasons) ![]const Row {
    var list: std.ArrayList(Row) = .empty;
    var it = reasons.iterator();
    while (it.next()) |e| try list.append(a, .{ e.key_ptr.*, e.value_ptr.* });
    std.mem.sort(Row, list.items, {}, struct {
        fn lt(_: void, x: Row, y: Row) bool {
            return x[1] > y[1];
        }
    }.lt);
    return list.items;
}

fn printReasons(a: std.mem.Allocator, out: *std.Io.Writer, what: []const u8, reasons: *const Reasons) !void {
    try out.print("{s} by reason:\n", .{what});
    for (try byCount(a, reasons)) |r| try out.print("{d:6}  {s}\n", .{ r[1], r[0] });
}

fn usage(io: std.Io, why: []const u8) u8 {
    var buffer: [256]u8 = undefined;
    var stderr = std.Io.File.stderr().writerStreaming(io, &buffer);
    stderr.interface.print("rig-oracle: {s}; see the comment at the top of test/oracle/main.zig\n", .{why}) catch {};
    stderr.interface.flush() catch {};
    return 2;
}

/// `test/oracle/differences`: `program function direction class note...`,
/// `#` comments and blank lines skipped.
fn readAllowlist(a: std.mem.Allocator, io: std.Io, path: []const u8, allow: *std.StringHashMapUnmanaged(Allowed)) !void {
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(16 << 20));
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const program = words.next() orelse continue;
        const function = words.next() orelse continue;
        const direction = words.next() orelse continue;
        const class = words.next() orelse continue;
        // The compiler accepting what the oracle rejects is a possible
        // soundness hole: it always fails the run, so it is never listed.
        if (std.mem.eql(u8, direction, "prod-accepts")) {
            std.debug.print("{s}: `{s} {s}` lists a prod-accepts difference; those always fail and cannot be allowlisted\n", .{ path, program, function });
            return error.UnsoundAllowlisted;
        }
        const key = try std.mem.concat(a, u8, &.{ program, "\x00", function });
        try allow.put(a, key, .{ .direction = direction, .class = class });
    }
}

/// The copies tools/generic-diff.py knows the ordinary rules to refuse for
/// more than the instance needs, `PROGRAM NAME__S WHY` a line; none where
/// there is no such file beside the list of differences.
fn readKnown(a: std.mem.Allocator, io: std.Io, path: []const u8, known: *instances.Known) !void {
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20)) catch |e| switch (e) {
        error.FileNotFound => return,
        else => return e,
    };
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const program = words.next() orelse continue;
        const copy = words.next() orelse continue;
        const end = std.mem.find(u8, copy, "__") orelse copy.len;
        try known.put(a, try std.mem.concat(a, u8, &.{ "test/", program, "\x00", copy[0..end] }), {});
    }
}

/// `test/oracle/rejections`: `program function`, one a line, `#`
/// comments and blank lines skipped.
fn readRejects(a: std.mem.Allocator, io: std.Io, path: []const u8, rejects: *Rejects) !void {
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(16 << 20));
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const program = words.next() orelse continue;
        const function = words.next() orelse continue;
        try rejects.put(a, try std.mem.concat(a, u8, &.{ program, "\x00", function }), {});
    }
}

/// What a set must decide (`--coverage`).
const Coverage = union(enum) { floor: u32, ceiling: struct { unknown: u32, total: u32 } };

fn readCoverage(a: std.mem.Allocator, io: std.Io, path: []const u8, set: []const u8) !?Coverage {
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20));
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const name = words.next() orelse continue;
        if (!std.mem.eql(u8, name, set)) continue;
        const first = words.next() orelse return null;
        if (!std.mem.eql(u8, first, "unknown")) return .{ .floor = try std.fmt.parseInt(u32, first, 10) };
        const unknown = try std.fmt.parseInt(u32, words.next() orelse return null, 10);
        const word = words.next() orelse return null;
        if (std.mem.eql(u8, word, "for")) continue;
        if (!std.mem.eql(u8, word, "of")) return null;
        return .{ .ceiling = .{ .unknown = unknown, .total = try std.fmt.parseInt(u32, words.next() orelse return null, 10) } };
    }
    return null;
}

/// The most functions of `set` that may stay undecided for each reason: its
/// lines `SET unknown N for REASON`. Empty where it has none.
fn readReasons(a: std.mem.Allocator, io: std.Io, path: []const u8, set: []const u8) !Reasons {
    var out: Reasons = .empty;
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20));
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const rest = std.mem.cutPrefix(u8, line, try a.print("{s} unknown ", .{set})) orelse continue;
        const at = std.mem.find(u8, rest, " for ") orelse continue;
        try out.put(a, rest[at + " for ".len ..], try std.fmt.parseInt(u32, rest[0..at], 10));
    }
    return out;
}

/// `--lambda`: one line, `name<TAB>verdict<TAB>program`. The verdict is
/// the compiler's on the whole program, `accept` or `reject` and its first
/// error; the program is λRig's forms, or `outside` and why.
fn exportProgram(a: std.mem.Allocator, io: std.Io, name: []const u8, path: []const u8, out: *std.Io.Writer) !void {
    var graph = modules.ModuleGraph.init(a, io);
    graph.loadRoot(path) catch |err| {
        try out.print("{s}\treject cannot load: {s}\toutside a program that does not load\n", .{ name, @errorName(err) });
        return;
    };
    var first: []const u8 = if (graph.errors.items.len > 0) graph.errors.items[0] else "";
    if (first.len == 0) for (graph.modules.items) |m| {
        for (m.sema.diagnostics.items) |d| if (d.severity == .@"error") {
            first = d.message;
            break;
        };
        if (first.len > 0) break;
    };
    const rejected = graph.hasErrors();
    if (rejected and first.len == 0) first = "an error";
    const flat = try a.dupe(u8, first);
    for (flat) |*c| if (c.* == '\t' or c.* == '\n') {
        c.* = ' ';
    };
    try out.print("{s}\t{s}{s}{s}\t", .{ name, if (rejected) "reject" else "accept", if (rejected) " " else "", if (rejected) flat else "" });
    const root = for (graph.modules.items) |*m| {
        if (!m.is_std) break m;
    } else {
        try out.writeAll("outside no module\n");
        return;
    };
    if (root.ir == .nil) {
        try out.writeAll("outside a program that does not parse\n");
        return;
    }
    switch (try lambda.exportModule(a, root)) {
        .program => |p| try out.print("{s}\n", .{p}),
        .outside => |why| try out.print("outside {s}\n", .{why}),
    }
}

const StdFile = struct { name: []const u8, path: []const u8 };

/// The std modules the program at `path` uses, each by its name and the
/// file a text read inside it follows: its own, or its directory's last.
fn stdFiles(a: std.mem.Allocator, io: std.Io, path: []const u8) ![]const StdFile {
    var graph = modules.ModuleGraph.init(a, io);
    graph.std_dir = instances.std_dir;
    graph.loadRoot(path) catch return error.CannotLoad;
    var out: std.ArrayList(StdFile) = .empty;
    for (graph.modules.items) |m| if (m.is_std) {
        try out.append(a, .{ .name = std.mem.cutPrefix(u8, m.name, "std.") orelse m.name, .path = fileOf(m) });
    };
    return out.items;
}

/// The file a text read inside module `m` follows.
fn fileOf(m: modules.Module) []const u8 {
    return if (m.parts.len > 0) m.parts[m.parts.len - 1].path else m.display;
}

fn checkProgram(
    a: std.mem.Allocator,
    io: std.Io,
    name: []const u8,
    path: []const u8,
    opts: Options,
    allow: *std.StringHashMapUnmanaged(Allowed),
    rejects: *Rejects,
    known: *const instances.Known,
    reasons: *Reasons,
    unwritten: *Reasons,
    incomplete: *Reasons,
    keep: std.mem.Allocator,
    out: *std.Io.Writer,
    totals: *Totals,
) !void {
    totals.programs += 1;
    var graph = modules.ModuleGraph.init(a, io);
    graph.std_dir = instances.std_dir;
    if (opts.inside) |file| graph.held = .{ .path = file, .text = try std.mem.concat(a, u8, &.{ try std.Io.Dir.cwd().readFileAlloc(io, file, a, .limited(16 << 20)), "\n", opts.inside_text }) };
    graph.loadRoot(path) catch |err| {
        try out.print("FAIL {s}: cannot load: {s}\n", .{ name, @errorName(err) });
        totals.failures += 1;
        return;
    };
    if (opts.joined) return out.writeAll(try instances.joinedText(a, graph.modules.items));
    if (graph.modules.items.len == 0) {
        try out.print("FAIL {s}: cannot load: {s}\n", .{ name, if (graph.errors.items.len > 0) graph.errors.items[0] else "no module" });
        totals.failures += 1;
        return;
    }
    // The generic bodies a call may run, in any module of the program.
    lower.setProgram(a, graph.modules.items);
    if (opts.inside) |file| for (graph.modules.items) |m| {
        if (std.mem.eql(u8, fileOf(m), file)) break;
    } else {
        try out.print("FAIL {s}: uses no module `{s}`, so nothing is judged\n", .{ name, file });
        totals.failures += 1;
    };
    var own: u32 = 0;
    for (graph.modules.items) |m| own += @intFromBool(!m.is_std);
    const all: ?std.AutoHashMapUnmanaged(modules.ModuleId, instances.Result) = if (own > 1 and opts.inside == null and !opts.std_bodies) try instances.checkAll(a, io, name, path, known, graph.modules.items) else null;
    for (graph.modules.items) |*m| {
        if (if (opts.inside) |file| !std.mem.eql(u8, fileOf(m.*), file) else m.is_std != opts.std_bodies) continue;
        if (m.ir == .nil) {
            totals.unparsed += 1;
            continue;
        }
        var units: std.ArrayList(Unit) = .empty;
        try collectUnits(a, m, &units);
        countUnjudged(m.ir, totals);
        const written: ?instances.Result = if (all) |x| x.get(m.id) else if (if (opts.inside != null) true else m.id == 1 and !opts.std_bodies) try instances.check(a, io, name, path, known, m) else null;
        lower.setProgram(a, graph.modules.items);
        if (written) |w| {
            totals.instances += w.written;
            for (w.undecided.items) |why| {
                totals.unwritten += 1;
                if (opts.verbose) try out.print("{s}: an instance is undecided: {s}\n", .{ name, why });
                if (opts.stats) try tally(keep, unwritten, why);
            }
        }
        // A generic no driver reaches is one that no instance of is judged.
        if (opts.drivers != null) for (units.items) |unit| if (isGeneric(unit)) {
            const span = m.parser.span(unit.decl);
            const reached = if (written) |w| for (w.reached.items) |pos| {
                if (pos >= span.start and pos < span.end) break true;
            } else false else false;
            if (reached) continue;
            try out.print("FAIL {s} {s}.{s}: a generic no driver reaches, so no instance of it is judged\n", .{ name, m.name, unit.name });
            totals.failures += 1;
        };
        try checkStated(a, m, units.items, name, written, out, totals);
        for (units.items) |unit| {
            totals.functions += 1;
            const span = m.parser.span(unit.decl);
            const prod: Prod = if (!m.own_ran or diag.hasTypeErrorsIn(m.sema.diagnostics.items[0..m.own_diags[0]])) .sema else blk: {
                for (m.sema.diagnostics.items[m.own_diags[0]..m.own_diags[1]]) |d| {
                    if (d.severity == .@"error" and d.module == 0 and d.pos >= span.start and d.pos < span.end) break :blk .reject;
                }
                break :blk .accept;
            };
            if (prod == .sema) {
                totals.untyped += 1;
                if (!opts.sema) continue;
                const verdict = try decide(a, m, unit, null);
                try out.print("{s} {s} prod=sema ref={s}", .{ name, unit.name, @tagName(verdict) });
                switch (verdict) {
                    .reject => |f| {
                        const lc = diag.lineCol(m.source, f.pos);
                        try out.print(" {s} {d}:{d} {s}", .{ @tagName(f.rule), lc.line, lc.col, f.reason });
                    },
                    .unknown => |why| try out.print(" ({s})", .{why}),
                    .accept => {},
                }
                try out.writeAll("\n");
                continue;
            }
            totals.checked += 1;
            const explain = if (opts.explain) |fname| std.mem.eql(u8, fname, unit.name) else false;
            const verdict = answered(written, unit) orelse try decide(a, m, unit, if (explain) out else null);
            const qualified = if (graph.modules.items.len > 1 and m.id != 1)
                try std.mem.concat(a, u8, &.{ m.name, ".", unit.name })
            else
                unit.name;
            // The oracle's own rejections, which the rejections file keeps:
            // one it decided otherwise is lost, and one not listed must be.
            if (opts.rejects) |file| {
                const rkey = try std.mem.concat(a, u8, &.{ name, "\x00", qualified });
                const listed = rejects.contains(rkey);
                if (verdict == .reject and !listed) {
                    try out.print("UNLISTED {s} {s}: the oracle rejects this function; add `{s} {s}` to {s}, so that losing it fails the run\n", .{ name, qualified, name, qualified, file });
                    totals.failures += 1;
                } else if (verdict != .reject and listed) {
                    try out.print("LOST {s} {s}: the oracle no longer rejects this function, which it did: the reference checker was weakened (ref={s}); remove it from {s} only if the program changed\n", .{ name, qualified, @tagName(verdict), file });
                    totals.failures += 1;
                }
            }
            // Accepted by the older rules for calls of generic code, with an
            // instance undecided: no accept, and said to be none.
            const older: ?[]const u8 = if (verdict == .accept) olderRules(written, unit) else null;
            if (older) |why| {
                totals.older += 1;
                if (opts.stats) try tally(keep, incomplete, why);
            }
            switch (verdict) {
                .accept => totals.accepted += @intFromBool(older == null),
                .reject => totals.rejected += 1,
                .unknown => |why| {
                    totals.unknown += 1;
                    if (opts.stats) try tally(keep, reasons, why);
                },
            }
            const differs = switch (verdict) {
                .accept => prod == .reject,
                .reject => prod == .accept,
                .unknown => false,
            };
            if (!differs and !opts.verbose) continue;
            if (differs) totals.differences += 1;
            const direction = if (prod == .accept) "prod-accepts" else "prod-rejects";
            const key = try std.mem.concat(a, u8, &.{ name, "\x00", qualified });
            var allowed = false;
            if (differs) if (allow.getPtr(key)) |entry| {
                if (std.mem.eql(u8, entry.direction, direction)) {
                    entry.used = true;
                    allowed = true;
                    totals.allowed += 1;
                }
            };
            // The compiler accepting what the oracle rejects fails the run,
            // and so does a stricter compiler whose difference is not listed.
            const fails = differs and prod == .accept;
            const unlisted = differs and prod == .reject and !allowed;
            if (fails or unlisted) totals.failures += 1;
            // A difference listed under one of the stricter rules is one
            // only while a body the function reaches has a call for it.
            const stricter: instances.Rules = if (isGeneric(unit)) instances.rulesOf(m, unit.decl) else if (written) |w| (if (w.answers.get(unit.name)) |x| x.stricter else .empty) else .empty;
            if (allowed) if (std.meta.stringToEnum(instances.Rule, allow.get(key).?.class)) |rule| if (!stricter.contains(rule)) {
                try out.print("FAIL {s} {s}: listed as stricter by `{s}`, for which no body it reaches has a call\n", .{ name, qualified, @tagName(rule) });
                totals.failures += 1;
            };
            const mark = if (!differs) "" else if (fails) "DIFF " else if (allowed) "allowed " else "STRICTER ";
            try out.print("{s}{s} {s} prod={s} ref={s}", .{ mark, name, qualified, @tagName(prod), if (older != null) "incomplete" else @tagName(verdict) });
            if (older) |why| try out.print(" (accepted by the older rules, with an instance undecided: {s})", .{why});
            switch (verdict) {
                .reject => |f| {
                    const lc = diag.lineCol(m.source, f.pos);
                    try out.print(" {s} {d}:{d} {s}", .{ @tagName(f.rule), lc.line, lc.col, f.reason });
                },
                .unknown => |why| try out.print(" ({s})", .{why}),
                .accept => {},
            }
            try out.writeAll("\n");
            if (unlisted) {
                var rules = stricter.iterator();
                while (rules.next()) |rule| try out.print("  ^ a body it reaches has a call the text refuses more strictly: `{s}`\n", .{@tagName(rule)});
            }
            if (unlisted) try out.print("  ^ unlisted: add `{s} {s} prod-rejects CLASS NOTE` to the allowlist, or fix the compiler or the oracle\n", .{ name, qualified });
        }
    }
}

/// Check the verdicts a module's `# oracle:` lines state.
fn checkStated(a: std.mem.Allocator, m: *const modules.Module, units: []const Unit, name: []const u8, written: ?instances.Result, out: *std.Io.Writer, totals: *Totals) !void {
    var lines = std.mem.tokenizeScalar(u8, m.source, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "# oracle: ")) continue;
        var words = std.mem.tokenizeScalar(u8, line["# oracle: ".len..], ' ');
        const function = words.next() orelse "";
        const want = words.next() orelse "";
        const rule = words.next();
        const unit = for (units) |u| {
            if (std.mem.eql(u8, u.name, function)) break u;
        } else {
            try out.print("FAIL {s}: `{s}` states a verdict for `{s}`, which is not a function here\n", .{ name, line, function });
            totals.failures += 1;
            continue;
        };
        const verdict = answered(written, unit) orelse try decide(a, m, unit, null);
        const older = if (verdict == .accept) olderRules(written, unit) else null;
        const ok = switch (verdict) {
            .accept => std.mem.eql(u8, want, if (older == null) "accept" else "incomplete") and rule == null,
            .reject => |f| std.mem.eql(u8, want, "reject") and (rule == null or std.mem.eql(u8, rule.?, @tagName(f.rule))),
            .unknown => std.mem.eql(u8, want, "unknown") and rule == null,
        };
        if (ok) continue;
        try out.print("FAIL {s} {s}: `{s}`, but the oracle decides {s}", .{ name, function, line, if (older != null) "incomplete" else @tagName(verdict) });
        if (older) |why| try out.print(" ({s})", .{why});
        switch (verdict) {
            .reject => |f| {
                const lc = diag.lineCol(m.source, f.pos);
                try out.print(" {s} {d}:{d} {s}", .{ @tagName(f.rule), lc.line, lc.col, f.reason });
            },
            .unknown => |why| try out.print(" ({s})", .{why}),
            .accept => {},
        }
        try out.writeAll("\n");
        totals.failures += 1;
    }
}

/// The verdict on function `unit` with the instances its calls reach, each
/// checked with its types written out; null for a generic body, which is
/// checked as declared, and where one can't be written and no other is
/// refused.
fn answered(written: ?instances.Result, unit: Unit) ?Verdict {
    const w = written orelse return null;
    const x = w.answers.get(unit.name) orelse return null;
    return x.verdict;
}

/// Why an instance `unit` reaches is undecided, so that its verdict is the
/// one the older rules give (`answered` is null); null where none is.
fn olderRules(written: ?instances.Result, unit: Unit) ?[]const u8 {
    const w = written orelse return null;
    if (w.unread) |why| return if (isGeneric(unit)) null else why;
    const x = w.answers.get(unit.name) orelse return null;
    return if (x.verdict == null) x.why else null;
}

/// Whether `unit` is a generic body, checked for any type it is given.
pub fn isGeneric(unit: Unit) bool {
    if (unit.generic_owner) return true;
    if (!unit.decl.isKind(.fun) and !unit.decl.isKind(.sub)) return false;
    const t = ir.get(unit.decl, .tparams);
    return t != .nil and t.items().len > 0;
}

/// The function bodies of a module, in declaration order.
pub fn collectUnits(a: std.mem.Allocator, m: *const modules.Module, units: *std.ArrayList(Unit)) !void {
    var names: std.StringHashMapUnmanaged(u32) = .empty;
    for (ir.Module.decls(m.ir)) |decl| try collectDecl(a, m, decl, .nil, false, units, &names);
}

fn collectDecl(a: std.mem.Allocator, m: *const modules.Module, decl: Sexp, owner: Sexp, generic: bool, units: *std.ArrayList(Unit), names: *std.StringHashMapUnmanaged(u32)) !void {
    const kind = decl.kind() orelse return;
    switch (kind) {
        .@"pub" => try collectDecl(a, m, ir.Pub.decl(decl), owner, generic, units, names),
        .fun, .sub, .drop_decl, .@"test" => {
            // A compile-time function runs in the checker, never when the
            // program does: it holds plain values, and makes no view.
            if (ir.get(decl, .body) == .nil or lib.rig.isCtFun(decl)) return;
            const base = switch (kind) {
                .drop_decl => "drop",
                .@"test" => lower.leafText(ir.Test.name(decl), m.source),
                else => lower.leafText(ir.get(decl, .name), m.source),
            };
            var name = if (owner.isKind(.api_add))
                try std.mem.concat(a, u8, &.{ "add_", lib.diag.textOf(m.source, m.sema.span(ir.ApiAdd.type(owner))), ".", base })
            else if (owner != .nil)
                try std.mem.concat(a, u8, &.{ lower.leafText(ir.get(owner, .name), m.source), ".", base })
            else if (kind == .@"test")
                try std.mem.concat(a, u8, &.{ "test", base })
            else
                base;
            // Spaces would split the allowlist's fields.
            if (std.mem.findScalar(u8, name, ' ') != null) {
                const copy = try a.dupe(u8, name);
                std.mem.replaceScalar(u8, copy, ' ', '_');
                name = copy;
            }
            const gop = try names.getOrPut(a, name);
            if (gop.found_existing) {
                gop.value_ptr.* += 1;
                name = try a.print("{s}#{d}", .{ name, gop.value_ptr.* });
            } else gop.value_ptr.* = 1;
            try units.append(a, .{ .name = name, .decl = decl, .owner = owner, .generic_owner = generic });
        },
        .@"struct", .@"enum" => for (ir.rest(decl, .members)) |member| try collectDecl(a, m, member, decl, false, units, names),
        .generic_struct, .generic_enum => for (ir.rest(decl, .members)) |member| try collectDecl(a, m, member, decl, true, units, names),
        // An API's defaults are generic over `Self`; an addition's methods
        // over its own type parameters, when it has them.
        .api => for (ir.rest(decl, .members)) |member| try collectDecl(a, m, member, decl, true, units, names),
        .api_add => for (ir.rest(decl, .members)) |member| try collectDecl(a, m, member, decl, ir.ApiAdd.type(decl).isKind(.generic_inst), units, names),
        else => {},
    }
}

/// Count what `collectUnits` leaves out of a module's declarations or a
/// type's members, `decls`.
fn countUnjudged(decls: Sexp, totals: *Totals) void {
    const list = if (decls.isKind(.module)) ir.Module.decls(decls) else ir.rest(decls, .members);
    for (list) |d0| {
        const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
        switch (d.kind() orelse continue) {
            .fun, .sub => if (ir.get(d, .body) != .nil and lib.rig.isCtFun(d)) {
                totals.compile_time += 1;
            },
            .@"struct", .@"enum", .generic_struct, .generic_enum, .api, .api_add => countUnjudged(d, totals),
            .set => totals.values += 1,
            else => {},
        }
    }
}

var working: std.heap.ArenaAllocator = .init(std.heap.page_allocator);

/// The reference verdict on one function.
pub fn decide(kept: std.mem.Allocator, m: *const modules.Module, unit: Unit, explain: ?*std.Io.Writer) !Verdict {
    // What it takes is given back before the next function's.
    _ = working.reset(.{ .retain_with_limit = 64 << 20 });
    const a = working.allocator();
    var func = lower.lowerUnit(a, m, unit) catch |err| switch (err) {
        error.Abstain => return .{ .unknown = lower.abstain_reason },
        else => |e| return e,
    };
    if (explain) |w| try core.dump(&func, w);
    if (try flow.check(a, &func) orelse func.uncopied) |finding|
        return .{ .reject = .{ .rule = finding.rule, .pos = finding.pos, .reason = try kept.dupe(u8, finding.reason) } };
    if (func.unsure) |why| return .{ .unknown = why };
    return .accept;
}
