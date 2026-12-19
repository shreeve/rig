//! Rig compiler CLI. `usage` below is the reference; docs/internals/INTERNALS.md
//! describes the pipeline behind each command.
//!
//! `run`, `build`, `test`, and `emit` never emit a program the checkers
//! reject. They write the emitted package (one `.zig` file per module
//! plus the runtime in `rig/`) to the output directory, then hand it to
//! the Zig toolchain.

const std = @import("std");
const stable = @import("stable.zig");
const builtin = @import("builtin");
const build_options = @import("build_options");
const parser = @import("parser.zig");
const ir = parser.ir;
const rig = @import("rig.zig");
const rt = @import("names.zig").rt;
const decl = @import("names.zig").decl;
const diag = @import("diag.zig");
const fixits = @import("fixits.zig");
const emit = @import("emit.zig");
const symbols = @import("symbols.zig");
const units = @import("units.zig");
const bolt = @import("bolt.zig");
const macho_seal = @import("macho_seal.zig");
const pgo = @import("pgo.zig");
const timing = @import("timing.zig");
const emit_facts = @import("facts.zig");
const modules = @import("modules.zig");
const sema = @import("sema.zig");
const lower = @import("lower.zig");
const proofs = @import("proofs.zig");
const lsp = @import("lsp.zig");
const frames = @import("frames.zig");
const map_trace = @import("map_trace.zig");
/// The runtime's cells in a split build (`src/split.zig`), written beside
/// the runtime.
const split_filename = "rig/split.zig";
const split_source = @embedFile("split.zig");

/// The word where `bin/rig` writes the program's code ranges
/// (`src/code_word.zig`), written beside the runtime, which reads it.
const code_word_filename = "rig/code_word.zig";
const code_word_source = @embedFile("code_word.zig");

const usage =
    \\Rig: a systems language with visible ownership, compiled to Zig.
    \\
    \\Usage: rig <command> [options] <file.rig>
    \\       rig run [options] <file.rig> -- <program arguments>
    \\       rig build --release --bolt [options] <file.rig> -- <workload>
    \\       rig build --bolt --bolt-profile=<file> -o <out> <executable>
    \\       rig build --release --pgo [options] <file.rig> -- <workload>
    \\       rig batch build [--release] [--preempt] [--keys] <dir> <file.rig>...
    \\       rig batch run <dir> <n>
    \\       rig clean
    \\       rig lsp
    \\
    \\Commands:
    \\  check     Check the program and its imports; for a file of a directory
    \\            module, the module
    \\  run       Check, build, and run the program
    \\  build     Check and build a native executable; with --release, warn
    \\            about a function whose frame passes a page because of
    \\            what is inlined into it, naming what to mark `called`
    \\  test      Check, build, and run the program's `test` blocks,
    \\            deterministically (`--seed`); `rig test std.NAME` runs
    \\            those of the standard library's module std.NAME
    \\  emit      Check, then print the root module's Zig to stdout
    \\  batch     Build many programs into one executable, <dir>/bin, with
    \\            one copy of the runtime (build), and run program <n> of it
    \\            as `run` runs a program (run): test/rig.rip's packs. Its
    \\            internal `--preempt`, for the test runner alone, builds a
    \\            batch preempted by signal, as a program is built (a
    \\            program with local tasks is then built alone). With
    \\            `--keys` it builds nothing and writes nothing: it prints
    \\            each program's build key, `N<TAB>KEY<TAB>FILE` (KEY `-`
    \\            for one built alone), for tools/fast-core
    \\  clean     Remove the programs rig built in its cache (see RIG_OUT_DIR)
    \\  lsp       Serve the language server protocol on stdin and stdout, for
    \\            an editor (editors/README.md)
    \\
    \\Options:
    \\  --tests                Check what `rig test` builds: for a directory
    \\                         module, its `*_test.rig` files too (check)
    \\  --facts                Print the root module's syntax facts after
    \\                         checking it (check): every IR node with its
    \\                         kind, span, and role-named children
    \\  --facts=sema           Print the facts sema recorded for the root
    \\                         module's expressions instead (check)
    \\  --facts=storage        Print the hidden storage emit makes for the
    \\                         root module instead (check)
    \\  --facts=proofs         Print the tests of the root module that are
    \\                         known to pass, which emit omits (check)
    \\  --facts=lir            Print the root module's lowered IR: each
    \\                         body's vars and steps, and the bodies not
    \\                         yet lowered (check)
    \\  --facts=frames         Print each frame owner of the root module
    \\                         (a function, closure, test, or drop body)
    \\                         with its account: the operations its code
    \\                         runs (the size inlining reads), the bytes of
    \\                         values it keeps on its stack, as the frame
    \\                         check counts them, its reach, what the calls
    \\                         of functions marked `inline` land in it, and
    \\                         what the functions the compiler inlines add
    \\                         (check)
    \\  --facts=frames-all     The same for every module, the standard
    \\                         library's too, each after a `== NAME` line
    \\                         (check)
    \\  --tasks                List each local task (check): a task given a
    \\                         value, or a view of one, that stays on one
    \\                         thread, such as a `*T` handle, runs on the
    \\                         thread of the task that makes it, which
    \\                         stays there too.
    \\                         Each line gives the task's place, the part
    \\                         that pins it, and the type in that part that
    \\                         cannot go to another core
    \\  --fixes=json           Print every error as one JSON document
    \\                         instead (check), with no cap: each that
    \\                         carries a fix with its rule, its kind
    \\                         (exact or suggestion), and its edits as
    \\                         byte ranges of its file; warnings listed
    \\                         apart, under `warnings`
    \\  --time                 Print the time each pass of the compiler
    \\                         takes, summed over the modules (check)
    \\  --release              Optimize (run, build, test) in Zig's safe
    \\                         mode, which keeps every check Rig adds:
    \\                         overflow, conversions, bounds. Default:
    \\                         debug, leak-checked. `--release=safe` is
    \\                         the same
    \\  --seed=<n>             Run deterministically with seed n (run, test):
    \\                         on one thread, with a virtual clock that
    \\                         sleeps take no time on, the seed choosing
    \\                         which ready task runs next, so the same seed
    \\                         runs the same way again. `rig test` runs so
    \\                         with seed 1 unless given one
    \\  --seeds=<k>            Run the tests with each seed from 1 to k,
    \\                         stopping at the first that fails (test)
    \\  -o <path>              Executable to write (build; default ./<name>)
    \\  --units=<n>            Build as n units, each compiled on its own
    \\                         core and then linked (build, run, test). By
    \\                         default a large program's debug build is
    \\                         split when Zig compiles it with LLVM (every
    \\                         target but x86-64); `--units=1` never
    \\                         splits. A split release build runs slower
    \\  --strip                Build without debug information (build),
    \\                         which Zig spends most of a large release
    \\                         build writing. The executable has no
    \\                         names or lines for a profiler or a
    \\                         debugger, a debug build's panic prints
    \\                         its message and no trace, and a release
    \\                         build warns of no frame larger than a
    \\                         page, which a note says. Not with `--bolt`
    \\  --bolt                 Lay the release build out again with LLVM's
    \\                         BOLT, by where <workload> (after `--`) runs
    \\                         it under perf (build; Linux, with perf,
    \\                         perf2bolt, and llvm-bolt)
    \\  --bolt-profile=<file>  Keep BOLT's profile in <file>; with no
    \\                         workload, lay the build out by <file>.
    \\                         Given an executable a `--bolt` build
    \\                         wrote, in place of <file.rig>, `--bolt`
    \\                         lays a copy of it out into <out>, compiling
    \\                         nothing: one machine builds, another whose
    \\                         processor records branches lays it out
    \\  --pgo                  Optimize the release build by LLVM's
    \\                         profile-guided optimization, trained on
    \\                         where <workload> (after `--`) runs it
    \\                         (build; on Linux, a program that links no
    \\                         C library, with llvm-profdata and the
    \\                         profile runtime of Zig's LLVM; on the Mac,
    \\                         with Apple's command-line tools)
    \\                         `rig emit --pgo` shows the Zig such a
    \\                         build compiles, which inlines less
    \\  --pgo-profile=<file>   Keep the profile in <file>; with no
    \\                         workload, optimize the build by <file>
    \\  -h, --help             Show this help
    \\  -V, --version          Show the version
    \\
    \\Debugging the compiler:
    \\  tokens     Dump the token stream
    \\  parse      Print the parse tree
    \\  normalize  Print the semantic IR
    \\
    \\Environment:
    \\  RIG_OUT_DIR      Directory for the emitted package and its Zig
    \\                   build cache (default: a per-project directory
    \\                   under $XDG_CACHE_HOME/rig, or ~/.cache/rig,
    \\                   where run, build, and test, at most once a
    \\                   day, remove the directories unused for 5 days,
    \\                   and only in a home holding rig's CACHEDIR.TAG;
    \\                   a relative XDG_CACHE_HOME or HOME is ignored)
    \\  RIG_CACHE_MAX_GB The most gigabytes that cache holds (default 10;
    \\                   0 for no limit): over it, the least recently
    \\                   used directories go, checked every run and
    \\                   trimmed at most every 10 minutes
    \\  RIG_BUILD_STORE  A store shared by every program and checkout:
    \\                   run, build, test, and batch build write the
    \\                   package to a directory in it named by a hash
    \\                   of everything the build reads, and build
    \\                   there, in place of RIG_OUT_DIR (or batch
    \\                   build's <dir>)
    \\  RIG_UNIT_LAUNCHER
    \\                   A command, split on spaces, that a split build
    \\                   (--units=N, N > 1) runs each unit's Zig compile
    \\                   under. `ripsaw run --` runs `ripsaw run -- zig
    \\                   build-obj ...`. The link, and a build of one
    \\                   unit, run Zig directly
    \\  RIG_RUN_STARTED  A file run and test delete at once, and create
    \\                   only once the program has started, which proves
    \\                   it ran. Any failure before the program starts
    \\                   prints `rig: the program did not run` and exits
    \\                   125
    \\  RIG_SEED         A program started with it set runs as `--seed`
    \\                   does, with that seed; an executable from build
    \\                   may then switch tasks only where one waits
    \\  RIG_LEAK_TRACE   Set to 1 when building to report each leaked
    \\                   allocation with its stack trace (slower)
    \\  RIG_HEAP_PROFILE Set to 1 when building to report, at exit, what
    \\                   owned the program's memory at its peak: live
    \\                   bytes by the type allocated (slower); set to
    \\                   `sites` to add the calls that held the most,
    \\                   as short stacks (much slower)
    \\  RIG_MAP_TRACE    Set to 1 when building to record every operation
    \\                   on a built-in Map or Set, 48 bytes each, in
    \\                   $RIG_MAP_TRACE_FILE (default rig-map-trace.bin)
    \\                   as the program runs, and each one's types in
    \\                   that file's name and `.types`; tools/map-trace.py
    \\                   reads them
    \\  RIG_FRAME_POINTERS
    \\                   Set to 1 when building with --release to keep
    \\                   frame pointers, for a profiler that walks them
    \\  RIG_STACK_PROTECTOR
    \\                   Set to 1 when building with --release to keep
    \\                   Zig's stack canaries where libc is linked
    \\  RIG_SANITIZE     Set to 1 when building a Debug program to make
    \\                   any use of freed memory crash where it happens
    \\                   (much slower; the test suite sets it)
    \\  RIG_NO_PROOFS    Set to 1 to make every test, as if the compiler
    \\                   proved none: the differential run of the proofs
    \\  RIG_VERIFY_PROOFS
    \\                   Set to 1 when building with --release to make
    \\                   the tests the compiler proved, and omits, as
    \\                   assertions, as every debug build does
    \\  RIG_TABLE_FALLBACK
    \\                   Set to 1 when building to hold each table of
    \\                   zeros as targets with no lazily zeroed pages do:
    \\                   committed as it is written, with a test
    \\  RIG_STRICT_OPTIONALS
    \\                   Set to 1 to hold every object's optional as a
    \\                   tagged struct, so a program compiles only if the
    \\                   compiler writes every operation on one through
    \\                   the runtime's optional helpers: a test of the
    \\                   compiler
    \\  RIG_STD          For developing the standard library: a directory
    \\                   to read it from, in place of the copy built into
    \\                   rig
    \\  ZIG              The Zig 0.17 executable (default: zig on PATH)
    \\
;

const Command = enum { tokens, parse, normalize, check, run, build, @"test", emit, clean };

/// Zig's optimize mode for the program being built.
const Mode = enum {
    debug,
    safe,

    fn zigFlag(mode: Mode) []const u8 {
        return switch (mode) {
            .debug => "-Odebug",
            .safe => "-Osafe",
        };
    }

    /// The flags after the mode's. A release build omits frame pointers,
    /// which frees a register and a prologue in every function, unless
    /// `RIG_FRAME_POINTERS=1` keeps them, for a profiler that walks frame
    /// pointers (`perf record -g`); Zig's own unwinder reads the unwind
    /// tables, which stay. A release build also leaves out stack
    /// canaries, which Zig adds wherever libc is linked (every macOS
    /// program): safe Rig checks or proves every index, so a canary
    /// guards only `raw` code and the runtime's Zig, and checking one in
    /// each function that keeps an array on its stack costs a hot path
    /// a load, a compare and a branch. `RIG_STACK_PROTECTOR=1` keeps them.
    /// A debug build on x86_64 asks for LLVM, which Zig uses for one
    /// everywhere else: Zig's own x86_64 backend lets an atomic overwrite
    /// a compare's result in the flags (ZIG-0.17.md §24).
    fn releaseFlags(mode: Mode, env: Env) []const []const u8 {
        if (mode == .debug) return if (builtin.cpu.arch == .x86_64) &.{"-fllvm"} else &.{};
        const frame = env.flag("RIG_FRAME_POINTERS");
        const canary = env.flag("RIG_STACK_PROTECTOR");
        if (frame and canary) return &.{};
        if (frame) return &.{"-fno-stack-protector"};
        if (canary) return &.{"-fomit-frame-pointer"};
        return &.{ "-fomit-frame-pointer", "-fno-stack-protector" };
    }
};

/// What `check --facts` prints: the IR's syntax facts, sema's, the
/// hidden storage emit makes, the tests known to pass, or each frame's
/// counted bytes.
const Facts = enum { none, syntax, sema, storage, proofs, frames, frames_all, lir };

/// What `check --fixes` prints: every error as JSON, each fix-it with
/// its edits (`json`), or the fix-it table's rules, with no program
/// (`rules`, for test/cli/fixits.sh).
const Fixes = enum { none, json, rules };

const Options = struct {
    command: Command,
    path: []const u8,
    mode: Mode = .debug,
    out_path: ?[]const u8 = null,
    facts: Facts = .none,
    fixes: Fixes = .none,
    /// `check --time`: print the time of each pass.
    time: bool = false,
    /// `check --tasks`: list each local task and what pins it.
    tasks: bool = false,
    /// `build --bolt` (src/bolt.zig): the workload is `program_args`.
    bolt: bool = false,
    bolt_profile: ?[]const u8 = null,
    /// `build --bolt` of an executable a `--bolt` build wrote, not of a
    /// .rig file: lay it out with no compile (`bolt.layOut`).
    bolt_input: bool = false,
    /// `build --pgo` (src/pgo.zig): the workload is `program_args`.
    pgo: bool = false,
    pgo_profile: ?[]const u8 = null,
    /// `rig check --tests`: check the program as `rig test` builds it.
    tests: bool = false,
    /// `rig run file.rig -- args...`: the program's own arguments.
    program_args: []const []const u8 = &.{},
    /// `--seed=n`: run deterministically with seed `n` (run, test).
    seed: ?u64 = null,
    /// `rig test --seeds=k`: run the tests with each seed from 1 to `k`.
    seeds: ?u64 = null,
    /// `rig test std.NAME`: `path` names a module of the standard
    /// library, not a file.
    std_module: bool = false,
    /// `build --strip`: every Zig compile leaves out debug information.
    strip: bool = false,
    /// `--units=N` (build, run): build the program as `N` units
    /// (`units.count` decides otherwise).
    units: ?u16 = null,
};

const Env = struct {
    map: *const std.process.Environ.Map,

    fn get(env: Env, name: []const u8) ?[]const u8 {
        const value = env.map.get(name) orelse return null;
        return if (value.len > 0) value else null;
    }

    fn zig(env: Env) []const u8 {
        return env.get("ZIG") orelse "zig";
    }

    /// The command `RIG_UNIT_LAUNCHER` names, split on spaces, which a
    /// split build runs each unit's `zig build-obj` under
    /// (`buildSplit`): empty when it is unset or empty.
    fn unitLauncher(env: Env, allocator: std.mem.Allocator) ![]const []const u8 {
        const value = env.get("RIG_UNIT_LAUNCHER") orelse return &.{};
        var words: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeScalar(u8, value, ' ');
        while (it.next()) |word| try words.append(allocator, word);
        return words.items;
    }

    fn leakTrace(env: Env) bool {
        return env.flag("RIG_LEAK_TRACE");
    }

    fn heapProfile(env: Env) bool {
        return env.flag("RIG_HEAP_PROFILE");
    }

    fn heapSites(env: Env) bool {
        const value = env.get("RIG_HEAP_PROFILE") orelse return false;
        return std.mem.eql(u8, value, "sites");
    }

    fn mapTrace(env: Env) bool {
        return env.flag("RIG_MAP_TRACE");
    }

    fn sanitize(env: Env) bool {
        return env.flag("RIG_SANITIZE");
    }

    fn verifyProofs(env: Env) bool {
        return env.flag("RIG_VERIFY_PROOFS");
    }

    /// `RIG_TABLE_FALLBACK`: a reserved table is committed as it is
    /// written, as on a target with no lazily zeroed pages (`table.zig`).
    fn tableFallback(env: Env) bool {
        return env.flag("RIG_TABLE_FALLBACK");
    }

    /// Set, and not to `0`.
    fn flag(env: Env, name: []const u8) bool {
        const value = env.get(name) orelse return false;
        return !std.mem.eql(u8, value, "0");
    }

    /// The settings a root module gives the runtime (`RootConfig`): those
    /// that ask for leak traces, the sanitizer, or the assertions of
    /// proven tests, from the environment; those that run a program's
    /// tasks on the scheduler, with the guard below each task's stack
    /// (`tasks`, `taskGuardOf`); the one that marks a program that makes
    /// actors, whose waits a deadlock's walk follows (`actors`); those
    /// that ask the runtime for what only some programs read (`reads`);
    /// and, in a package `rig run` or `rig test` builds (`hook`), the
    /// variable naming the file the program creates as it starts
    /// (`buildCommand`).
    fn rootConfig(env: Env, hook: bool, tasks: ?u64, actors: bool, reads: Reads) RootConfig {
        return .{
            .tasks = tasks != null,
            .task_guard = tasks,
            .dense_stride = if (tasks != null) sema.denseStride(builtin.os.tag) else null,
            // A program that makes tasks and never sets how many workers
            // run starts them as `main` starts (`sched.runMain`). A batch's
            // root names none of this: its one runtime serves programs
            // that make no task too.
            .start_early = tasks != null and !reads.workers,
            .actors = actors,
            .since_start = reads.since_start,
            .memory = reads.memory,
            .leak_trace = env.leakTrace(),
            .heap_profile = env.heapProfile(),
            .heap_sites = env.heapSites(),
            .map_trace = env.mapTrace(),
            .sanitize = env.sanitize(),
            .verify_proofs = env.verifyProofs(),
            .table_fallback = env.tableFallback(),
            .run_started = if (hook) program_started_var else null,
        };
    }
};

/// The `rig.Config` a root module declares as `__rig_config`
/// (runtime.zig), written with each field that differs from its default;
/// a root whose every field has its default declares none. Each field is
/// one of `rig.Config`'s, by name.
const RootConfig = struct {
    tasks: bool = false,
    task_guard: ?u64 = null,
    dense_stride: ?u64 = null,
    start_early: bool = false,
    preempt: bool = false,
    actors: bool = false,
    since_start: bool = false,
    memory: bool = false,
    leak_trace: bool = false,
    sanitize: bool = false,
    heap_profile: bool = false,
    heap_sites: bool = false,
    map_trace: bool = false,
    verify_proofs: bool = false,
    table_fallback: bool = false,
    pgo: bool = false,
    interrupt: bool = false,
    run_started: ?[]const u8 = null,
    /// The file of the program's error glue (`emit.writeErrorGlue`).
    error_glue: ?[]const u8 = null,

    fn write(c: RootConfig, w: *std.Io.Writer) !void {
        var first = true;
        const info = @typeInfo(RootConfig).@"struct";
        inline for (info.field_names, info.field_types) |name, T| {
            comptime std.debug.assert(@hasField(@import("runtime.zig").Config, name));
            const v = @field(c, name);
            const set = if (T == bool) v else v != null;
            if (set) {
                try w.writeAll(if (first) "\npub const " ++ decl(.config) ++ ": rig.Config = .{ ." else ", .");
                first = false;
                try w.print("{s} = ", .{name});
                if (T == bool) {
                    try w.writeAll("true");
                } else if (T == ?u64) {
                    try w.print("{d}", .{v.?});
                } else if (comptime std.mem.eql(u8, name, "error_glue")) {
                    try w.print("@import(\"{s}\").Glue", .{v.?});
                } else try w.print("\"{s}\"", .{v.?});
            }
        }
        if (!first) try w.writeAll(" };\n");
    }
};

pub fn main(init: std.process.Init) !void {
    // A general allocator, not `init.arena`: the checkers' tables grow,
    // and an arena would keep every buffer a table grew out of.
    const allocator = std.heap.smp_allocator;
    const io = init.io;
    const env: Env = .{ .map = init.environ_map };
    // The read-view projection is the rule; `RIG_PROJECTION=0` turns it
    // off for this release, to compare and to bisect.
    sema.projection = !std.mem.eql(u8, env.get("RIG_PROJECTION") orelse "1", "0");
    sema.projection_stats = sema.projection and env.flag("RIG_PROJECTION_STATS");
    sema.projection_verify = sema.projection and env.flag("RIG_PROJECTION_VERIFY");
    sema.closure_memo_verify = env.flag("RIG_CLOSURE_MEMO_VERIFY");
    const args = try init.minimal.args.toSlice(allocator);
    // `rig lsp` serves an editor until it says `exit`.
    if (args.len > 1 and eql(args[1], "lsp")) {
        for (args[2..]) |arg| if (!eql(arg, "--stdio")) usageError("`rig lsp` takes no arguments; it serves on stdin and stdout", .{});
        std.process.exit(lsp.run(io, init.environ_map));
    }
    if (args.len > 1 and eql(args[1], "batch")) std.process.exit(try batchCommand(allocator, io, env, args[2..]));
    const opts = parseArgs(io, args[@min(1, args.len)..]);

    switch (opts.command) {
        .clean => clean(allocator, io, env),
        .tokens, .parse, .normalize => {
            const source = std.Io.Dir.cwd().readFileAlloc(io, opts.path, allocator, .limited(modules.max_source_bytes + 1)) catch |err|
                fatal("error: cannot read `{s}`: {s}", .{ opts.path, modules.fileError(err) });
            switch (opts.command) {
                .tokens => try dumpTokens(io, opts.path, source),
                .parse => try printTree(allocator, io, opts.path, source, .raw),
                .normalize => try printTree(allocator, io, opts.path, source, .semantic),
                else => unreachable,
            }
        },
        .check => {
            switch (opts.fixes) {
                .none => {},
                .json => return checkFixes(allocator, io, env, opts.path, opts.tests),
                .rules => return printFixRules(io),
            }
            var times: timing.Timing = .{ .io = io };
            var graph = try loadProject(allocator, io, env, opts.path, .module, opts.tests, false, if (opts.time) &times else null);
            defer graph.deinit();
            if (opts.tasks) try printLocalTasks(allocator, io, &graph);
            switch (opts.facts) {
                .none => {},
                .syntax => try printFacts(io, graph.root()),
                .frames, .frames_all => {
                    var buffer: [4096]u8 = undefined;
                    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
                    if (opts.facts == .frames) {
                        try printFrames(&writer.interface, graph.root());
                    } else for (graph.modules.items) |*m| {
                        try writer.interface.print("== {s}\n", .{m.name});
                        try printFrames(&writer.interface, m);
                    }
                    try writer.interface.flush();
                },
                .lir => {
                    const m = graph.root();
                    var buffer: [4096]u8 = undefined;
                    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
                    try lower.writeModule(allocator, m.sema, m.ir, &writer.interface);
                    try writer.interface.flush();
                },
                .sema, .storage, .proofs => {
                    const m = graph.root();
                    var buffer: [4096]u8 = undefined;
                    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
                    switch (opts.facts) {
                        .sema => try sema.writeFactsDump(m.sema, allocator, m.ir, &writer.interface),
                        .storage => try sema.writeStorageDump(m.sema, allocator, m.ir, &writer.interface),
                        else => try proofs.writeDump(m.sema, allocator, m.ir, &writer.interface),
                    }
                    try writer.interface.flush();
                },
            }
        },
        .emit => try emitCommand(allocator, io, env, opts.path, opts.pgo),
        .run, .build, .@"test" => {
            // Before the build, so a missing tool fails at once.
            const tools = if (opts.bolt) try bolt.Tools.find(allocator, io, env.get("PATH") orelse "/usr/bin:/bin", opts.program_args.len > 0) else null;
            if (opts.bolt_input) return bolt.layOut(allocator, io, tools.?, opts.path, opts.out_path.?, opts.program_args, opts.bolt_profile);
            const pgo_tools = if (opts.pgo) try pgo.Tools.find(allocator, io, env.get("PATH") orelse "/usr/bin:/bin", env.zig(), opts.program_args.len > 0) else null;
            buildCommand(allocator, io, env, opts, pgo_tools) catch |err| {
                if (program_pending) notRun("{s}", .{@errorName(err)});
                return err;
            };
            if (tools) |t| try bolt.optimize(allocator, io, t, opts.out_path orelse std.fs.path.stem(opts.path), opts.program_args, opts.bolt_profile);
        },
    }
}

fn parseArgs(io: std.Io, args: []const []const u8) Options {
    var command: ?Command = null;
    var path: ?[]const u8 = null;
    var mode: Mode = .debug;
    var out_path: ?[]const u8 = null;
    var facts: Facts = .none;
    var fixes: Fixes = .none;
    var time = false;
    var tasks = false;
    var split_units: ?u16 = null;
    var strip = false;
    var lay_out = false;
    var bolt_profile: ?[]const u8 = null;
    var profiled = false;
    var pgo_profile: ?[]const u8 = null;
    var seed: ?u64 = null;
    var seeds: ?u64 = null;
    var tests = false;
    var program_args: []const []const u8 = &.{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (eql(arg, "--")) {
            if (command != .run and !(command == .build and (lay_out or profiled))) usageError("arguments after `--` are for the program `rig run` runs, or the workload of `rig build --bolt` or `--pgo`", .{});
            program_args = args[i + 1 ..];
            break;
        }
        // `help` and `version` are commands only in the command's place,
        // so a file may have either name.
        const first = command == null;
        if (eql(arg, "-h") or eql(arg, "--help") or (first and eql(arg, "help"))) {
            printOut(io, "{s}", .{usage});
            std.process.exit(0);
        } else if (eql(arg, "-V") or eql(arg, "--version") or (first and eql(arg, "version"))) {
            printOut(io, "rig {s}\n", .{build_options.version});
            std.process.exit(0);
        } else if (eql(arg, "--release") or eql(arg, "--release=safe")) {
            mode = .safe;
        } else if (std.mem.startsWith(u8, arg, "--release=")) {
            releaseError(arg);
        } else if (eql(arg, "--tests")) {
            tests = true;
        } else if (std.mem.startsWith(u8, arg, "--seed=")) {
            seed = std.fmt.parseInt(u64, arg["--seed=".len..], 10) catch usageError("`--seed` takes a whole number: `--seed=7`", .{});
        } else if (std.mem.startsWith(u8, arg, "--seeds=")) {
            seeds = std.fmt.parseInt(u64, arg["--seeds=".len..], 10) catch usageError("`--seeds` takes a count of seeds: `--seeds=20`", .{});
            if (seeds.? == 0) usageError("`--seeds` takes a count of seeds, at least 1: `--seeds=20`", .{});
        } else if (eql(arg, "--facts")) {
            facts = .syntax;
        } else if (eql(arg, "--facts=sema")) {
            facts = .sema;
        } else if (eql(arg, "--facts=storage")) {
            facts = .storage;
        } else if (eql(arg, "--facts=proofs")) {
            facts = .proofs;
        } else if (eql(arg, "--facts=frames")) {
            facts = .frames;
        } else if (eql(arg, "--facts=frames-all")) {
            facts = .frames_all;
        } else if (eql(arg, "--facts=lir")) {
            facts = .lir;
        } else if (eql(arg, "--fixes=json")) {
            fixes = .json;
        } else if (eql(arg, "--fixes=rules")) {
            fixes = .rules;
        } else if (eql(arg, "--time")) {
            time = true;
        } else if (eql(arg, "--bolt")) {
            lay_out = true;
        } else if (std.mem.startsWith(u8, arg, "--bolt-profile=")) {
            bolt_profile = arg["--bolt-profile=".len..];
        } else if (eql(arg, "--pgo")) {
            profiled = true;
        } else if (std.mem.startsWith(u8, arg, "--pgo-profile=")) {
            pgo_profile = arg["--pgo-profile=".len..];
        } else if (eql(arg, "--tasks")) {
            tasks = true;
        } else if (eql(arg, "--strip")) {
            strip = true;
        } else if (std.mem.startsWith(u8, arg, "--units=")) {
            split_units = std.fmt.parseInt(u16, arg["--units=".len..], 10) catch usageError("`--units` takes a count of units: `--units=8`", .{});
            if (split_units.? == 0) usageError("`--units` takes a count of units, at least 1: `--units=8`", .{});
        } else if (eql(arg, "-o")) {
            i += 1;
            if (i == args.len) usageError("-o needs a path", .{});
            out_path = args[i];
        } else if (arg.len > 1 and arg[0] == '-') {
            if (command == .run and path != null) usageError("unknown option `{s}`; if it is the program's, write `rig run {s} -- {s}`", .{ arg, path.?, arg });
            usageError("unknown option `{s}`", .{arg});
        } else if (command == null) {
            command = std.meta.stringToEnum(Command, arg) orelse usageError("unknown command `{s}`", .{arg});
        } else if (path == null) {
            path = arg;
        } else {
            if (command == .run) programArgsFirst(path.?, args[i..]);
            usageError("unexpected argument `{s}`", .{arg});
        }
    }
    const cmd = command orelse {
        std.debug.print("{s}", .{usage});
        std.process.exit(2);
    };
    if (mode != .debug and cmd != .run and cmd != .build and cmd != .@"test")
        usageError("`--release` applies to run, build, and test", .{});
    if (out_path != null and cmd != .build) usageError("`-o` applies to build", .{});
    if (facts != .none and cmd != .check) usageError("`--facts` applies to check", .{});
    if (time and cmd != .check) usageError("`--time` applies to check", .{});
    if (fixes != .none and cmd != .check) usageError("`--fixes` applies to check", .{});
    if (fixes != .none and (facts != .none or time or tasks)) usageError("`--fixes` prints only the fixes: leave out `--facts`, `--time`, and `--tasks`", .{});
    if (fixes == .rules) {
        if (path != null) usageError("`rig check --fixes=rules` takes no file", .{});
        return .{ .command = cmd, .path = "", .fixes = fixes };
    }
    if (tasks and cmd != .check) usageError("`--tasks` applies to check", .{});
    if (split_units != null and cmd != .build and cmd != .run and cmd != .@"test") usageError("`--units` applies to build, run, and test", .{});
    if (split_units != null and split_units.? > 1 and (lay_out or profiled)) usageError("`--bolt` and `--pgo` build one unit: leave out `--units`", .{});
    if (strip and cmd != .build) usageError("`--strip` applies to build", .{});
    if (strip and lay_out) usageError("`--bolt` lays a build out by the names of its functions, which `--strip` leaves out: give one or the other", .{});
    if (lay_out and cmd != .build) usageError("`--bolt` applies to build", .{});
    // `rig build --bolt` of an executable a `--bolt` build wrote lays it
    // out with no compile: a machine whose processor records no branches
    // builds it, and one that does lays it out.
    const bolt_input = lay_out and path != null and isElf(io, path.?);
    if (bolt_input) {
        if (profiled) usageError("`--pgo` builds from a .rig file: `rig build --bolt` of an executable only lays it out", .{});
        const o = out_path orelse usageError("`rig build --bolt` of an executable needs `-o` for the laid-out copy", .{});
        if (std.mem.eql(u8, o, path.?)) usageError("`-o {s}` would write over the executable laid out", .{o});
    }
    if (lay_out and mode == .debug and !bolt_input) usageError("`--bolt` lays out a release build: add `--release`", .{});
    if (bolt_profile != null and !lay_out) usageError("`--bolt-profile` goes with `--bolt`", .{});
    if (lay_out and program_args.len == 0 and bolt_profile == null) usageError("`--bolt` needs a workload after `--` (`rig build --release --bolt -o prog prog.rig -- ./prog input`), or a saved `--bolt-profile=FILE`", .{});
    if (profiled and cmd != .build and cmd != .emit) usageError("`--pgo` applies to build, and to emit, which shows the Zig a `--pgo` build compiles", .{});
    if (pgo_profile != null and cmd == .emit) usageError("`rig emit --pgo` needs no profile: it shows the Zig any `--pgo` build compiles", .{});
    if (profiled and cmd == .build and mode == .debug) usageError("`--pgo` optimizes a release build: add `--release`", .{});
    if (pgo_profile != null and !profiled) usageError("`--pgo-profile` goes with `--pgo`", .{});
    if (profiled and cmd == .build and program_args.len == 0 and pgo_profile == null) usageError("`--pgo` needs a workload after `--` (`rig build --release --pgo -o prog prog.rig -- ./prog input`), or a saved `--pgo-profile=FILE`", .{});
    if (lay_out and profiled and program_args.len == 0 and (bolt_profile == null or pgo_profile == null)) usageError("`--bolt` and `--pgo` together need a workload after `--`, or a saved profile for each", .{});
    if (tests and cmd != .check) usageError("`--tests` applies to check; `rig test` builds the tests already", .{});
    if (seed != null and cmd != .run and cmd != .@"test") usageError("`--seed` applies to run and test", .{});
    if (seeds != null and cmd != .@"test") usageError("`--seeds` applies to test", .{});
    if (seed != null and seeds != null) usageError("give `--seed` for one seed or `--seeds` for several, not both", .{});
    if (cmd == .clean) {
        if (path != null) usageError("`rig clean` takes no file", .{});
        return .{ .command = cmd, .path = "" };
    }
    const file = path orelse usageError("`rig {s}` needs a .rig file", .{@tagName(cmd)});
    if (bolt_input) return .{ .command = cmd, .path = file, .mode = mode, .out_path = out_path, .bolt = true, .bolt_profile = bolt_profile, .bolt_input = true, .program_args = program_args };
    // `rig test` also takes a module of the standard library by its
    // name, `std.NAME`: a word with no `/` that is not a `.rig` file.
    if (cmd == .@"test" and std.mem.eql(u8, file, "std")) usageError("`rig test std` takes one module of the standard library: `rig test std.NAME`", .{});
    const std_module = cmd == .@"test" and std.mem.startsWith(u8, file, "std.") and !std.mem.endsWith(u8, file, ".rig") and std.mem.findScalar(u8, file, '/') == null;
    // `rig check` and `rig test` also take a directory module.
    const directory = !std_module and (cmd == .check or cmd == .@"test") and isDirectory(io, file);
    // `rig build` writes ./<name>: a file without `.rig` would be its own
    // output.
    const base = std.fs.path.basename(file);
    if (!std_module and !directory and (!std.mem.endsWith(u8, base, ".rig") or base.len == ".rig".len)) usageError("`{s}` is not a .rig file", .{file});
    // Every source file ends in `.rig`, so an executable never replaces
    // one, even where file names ignore case.
    if (out_path) |o| if (std.ascii.endsWithIgnoreCase(o, ".rig")) usageError("`-o {s}` would write the executable over a .rig file", .{o});
    return .{ .command = cmd, .path = file, .mode = mode, .out_path = out_path, .facts = facts, .fixes = fixes, .time = time, .tasks = tasks, .bolt = lay_out, .bolt_profile = bolt_profile, .pgo = profiled, .pgo_profile = pgo_profile, .tests = tests, .program_args = program_args, .seed = seed, .seeds = seeds, .std_module = std_module, .units = split_units, .strip = strip };
}

/// `rig check --facts=frames`: each frame owner of `m` with its account:
/// the operations its LIR runs (the size `inlining.decide` reads), its own
/// bytes and reach (`?` where no count knows them), the reach of what the
/// calls of marked `inline` functions land in it, and what the functions
/// the rule inlines into it add.
fn printFrames(w: *std.Io.Writer, m: *const modules.Module) !void {
    for (m.sema.frame_owners.items, 0..) |o, i| {
        const at = diag.lineCol(m.source, o.pos);
        const acc = m.sema.account(@intCast(i));
        if (acc.own) |own| {
            try w.print("{d}:{d} {s} {d} {d} {d} {d} {d}\n", .{ at.line, at.col, o.label, o.ops, own.bytes, own.reach, acc.marked.reach, acc.auto });
        } else try w.print("{d}:{d} {s} {d} ? ? {d} {d}\n", .{ at.line, at.col, o.label, o.ops, acc.marked.reach, acc.auto });
    }
}

/// `rig check --tasks`: each local task of the program's own modules,
/// the root's first, each module's in source order, with the part that
/// pins it to one thread.
fn printLocalTasks(allocator: std.mem.Allocator, io: std.Io, graph: *modules.ModuleGraph) !void {
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    for (graph.modules.items) |*m| {
        if (m.is_std) continue;
        var list: std.ArrayList(sema.LocalTask) = .empty;
        var it = m.sema.facts.local_tasks.valueIterator();
        while (it.next()) |t| try list.append(allocator, t.*);
        try stable.sort(sema.LocalTask, allocator, list.items, {}, struct {
            fn lessThan(_: void, a: sema.LocalTask, b: sema.LocalTask) bool {
                return a.pos < b.pos;
            }
        }.lessThan);
        const file: diag.File = .{ .source = m.source, .path = m.display, .parts = m.parts };
        for (list.items) |t| {
            const at = file.locate(t.pos);
            const lc = diag.lineCol(at.text, t.pos - at.start);
            try writer.interface.print("{s}:{d}:{d}: `{s}` is local, pinned to its maker's thread by {s}\n", .{ at.path, lc.line, lc.col, t.call, t.why });
        }
    }
    try writer.interface.flush();
}

/// A page of stack: a frame larger than it makes each call of its
/// function touch a fresh page, and on x86_64 probe the stack first.
const page_bytes: u64 = 4096;

/// `rig build --release`: warn about each function of the program's own
/// modules whose frame, as the executable `exe` reserves it, is larger
/// than a page though its own values fit in one: the functions inlined
/// into it make the rest. The warning names the largest of the Rig
/// functions it calls that no marker keeps out of line, to mark
/// `called`. A function whose own values pass a page is large as its
/// source shows, and a `rarely` one is cold: neither is named. Nothing
/// here changes the build.
fn warnFrames(allocator: std.mem.Allocator, io: std.Io, graph: *modules.ModuleGraph, exe: []const u8) void {
    warnFramesIn(allocator, io, graph, exe) catch {};
    sealDenseGuard(allocator, io, exe) catch {};
}

/// `sealDenseGuard` for the build `--pgo` trains on.
fn sealTrained(allocator: std.mem.Allocator, io: std.Io, exe: []const u8) void {
    sealDenseGuard(allocator, io, exe) catch {};
}

/// Write into the release executable `exe` the guard below its dense
/// stacks (`rt.denseGuard`): twice the most stack any of its functions may
/// reserve (`frames.largestReach`), a power of two and at least a page. The
/// frames of what Zig inlined exist only now. Any step that fails leaves
/// the executable as the linker wrote it, whose word says no dense stacks,
/// and so does a guard too large for the stride.
fn sealDenseGuard(allocator: std.mem.Allocator, io: std.Io, exe: []const u8) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, exe, allocator, .limited(1 << 32));
    const magic = "rig-dense-guard!";
    if (std.mem.indexOf(u8, bytes, magic) == null) return;
    const reach = (try frames.largestReach(allocator, bytes)) orelse return;
    const guard = @max(try std.math.ceilPowerOfTwo(u64, 2 * reach), @as(u64, std.heap.pageSize()));
    if (guard > sema.denseStride(builtin.os.tag) / 4) return;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, bytes, at, magic)) |i| : (at = i + magic.len) {
        std.mem.writeInt(u64, bytes[i + magic.len..][0..8], guard, .little);
    }
    const sealed = try std.fmt.allocPrint(allocator, "{s}.sealed", .{exe});
    defer std.Io.Dir.cwd().deleteFile(io, sealed) catch {};
    try writeFile(io, sealed, bytes);
    const mode = (try std.Io.Dir.cwd().statFile(io, exe, .{})).permissions;
    try std.Io.Dir.cwd().setFilePermissions(io, sealed, mode, .{});
    // A changed page invalidates the signature arm64 macOS requires.
    if (builtin.os.tag == .macos) {
        const r = try std.process.run(allocator, io, .{ .argv = &.{ "codesign", "-f", "-s", "-", sealed }, .stdout_limit = .limited(1 << 16), .stderr_limit = .limited(1 << 16) });
        if (!r.term.success()) return error.SignFailed;
    }
    try std.Io.Dir.cwd().rename(sealed, std.Io.Dir.cwd(), exe, io);
}

fn warnFramesIn(allocator: std.mem.Allocator, io: std.Io, graph: *modules.ModuleGraph, exe: []const u8) !void {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, exe, allocator, .limited(1 << 32)) catch return;
    // Each function's frame by its name without an instance's suffix:
    // the largest of its instances.
    var by_name: std.StringHashMapUnmanaged(u64) = .empty;
    for (try frames.read(allocator, bytes)) |f| {
        if (f.name.len == 0) continue;
        const gop = try by_name.getOrPut(allocator, try instanceBase(allocator, f.name));
        gop.value_ptr.* = if (gop.found_existing) @max(gop.value_ptr.*, f.bytes) else f.bytes;
    }
    const Callee = struct { name: []const u8, bytes: u64 };
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stderr().writerStreaming(io, &buffer);
    for (graph.modules.items) |*m| {
        if (m.is_std) continue;
        const file: diag.File = .{ .source = m.source, .path = m.display, .parts = m.parts };
        for (m.sema.frame_owners.items, 0..) |o, i| {
            // A `rarely` function is cold, so its frame costs little.
            if (o.kind != .function or rig.markerOf(o.root) == .rarely) continue;
            const reserved = by_name.get(try zigName(allocator, m, o)) orelse continue;
            if (reserved <= page_bytes) continue;
            const acc = m.sema.account(@intCast(i));
            const own = acc.own orelse continue;
            const own_bytes = own.bytes + acc.marked.bytes;
            if (own_bytes > page_bytes) continue;
            // The Rig functions it calls that no marker keeps out of line,
            // largest first: by the frame the executable gives one that
            // is still a function, else by the values the checker counts.
            var callees: std.ArrayList(Callee) = .empty;
            for (o.calls) |ci| {
                const call = m.sema.frame_calls.items[ci];
                const ref = switch (m.sema.callTargetOf(call.node) orelse continue) {
                    .function => |r| r,
                    .none => continue,
                };
                if (ref.module == 0 or ref.module > graph.modules.items.len) continue;
                const tm = graph.get(ref.module);
                if (tm.is_std) continue;
                for (tm.sema.frame_owners.items, 0..) |t, ti| {
                    if (t.kind != .function or t.pos != ref.pos) continue;
                    if (rig.markerOf(t.root) != .none) break;
                    const name = bareName(t.label);
                    const counted = if (tm.sema.account(@intCast(ti)).total()) |c| @as(u64, @intCast(@min(c.bytes, std.math.maxInt(u64)))) else 0;
                    const size = by_name.get(try zigName(allocator, tm, t)) orelse counted;
                    for (callees.items) |c| {
                        if (std.mem.eql(u8, c.name, name)) break;
                    } else try callees.append(allocator, .{ .name = name, .bytes = size });
                    break;
                }
            }
            try stable.sort(Callee, allocator, callees.items, {}, struct {
                fn moreThan(_: void, a: Callee, b: Callee) bool {
                    return a.bytes > b.bytes;
                }
            }.moreThan);
            const at = file.locate(o.pos);
            const lc = diag.lineCol(at.text, o.pos - at.start);
            try writer.interface.print("{s}:{d}:{d}: warning: `{s}` reserves {d} bytes of stack, more than a page ({d} bytes), though its own values take {d}: what is inlined into it holds the rest, and every call pays for the whole frame", .{ at.path, lc.line, lc.col, bareName(o.label), reserved, page_bytes, own_bytes });
            const shown = callees.items[0..@min(callees.items.len, 3)];
            for (shown, 0..) |c, k| {
                if (k == 0) try writer.interface.print("; to keep {s} out of line, mark {s} `called`: ", .{ if (shown.len == 1) "the function it calls" else "the largest functions it calls", if (shown.len == 1) "it" else "them" });
                try writer.interface.print("{s}`{s}`", .{ if (k == 0) "" else ", ", c.name });
            }
            try writer.interface.writeAll("\n");
        }
    }
    try writer.interface.flush();
}

/// A frame owner's name as a message shows it: its label without the
/// backticks.
fn bareName(label: []const u8) []const u8 {
    return std.mem.trim(u8, label, "`");
}

/// The name Zig gives function `o` of module `m` in the executable:
/// the module's file, then its type for a method, then its name.
fn zigName(allocator: std.mem.Allocator, m: *const modules.Module, o: sema.FrameOwner) ![]const u8 {
    const prefix = m.out_basename[0 .. m.out_basename.len - ".zig".len];
    const name = bareName(o.label);
    const base = name[if (std.mem.findScalarLast(u8, name, '.')) |d| d + 1 else 0..];
    if (o.member) return std.fmt.allocPrint(allocator, "{s}.{s}.{s}", .{ prefix, o.type_name, base });
    return std.fmt.allocPrint(allocator, "{s}.{s}", .{ prefix, base });
}

/// A symbol's name without what tells its instances apart: a type's
/// arguments, `(...)`, and a generic function's `__func_N` or
/// `__anon_N`.
fn instanceBase(allocator: std.mem.Allocator, name: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var depth: usize = 0;
    for (name) |c| {
        if (c == '(') depth += 1 else if (c == ')') {
            if (depth > 0) depth -= 1;
        } else if (depth == 0) try out.append(allocator, c);
    }
    var s = out.items;
    for ([_][]const u8{ "__func_", "__anon_" }) |tag| if (std.mem.findLast(u8, s, tag)) |at| {
        if (at + tag.len < s.len and std.ascii.isDigit(s[at + tag.len])) s = s[0..at];
    };
    return s;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// A `--release=MODE` other than `safe`: every build keeps Rig's checks,
/// and a program leaves them only where its source says so.
fn releaseError(arg: []const u8) noreturn {
    if (eql(arg, "--release=fast")) usageError("`--release=fast` is gone: every build keeps Rig's checks; write `+%`, `-%` or `*%` for wrapping arithmetic, or `raw` for Zig builtins", .{});
    usageError("unknown option `{s}`: `--release` builds in Zig's safe mode, which keeps Rig's checks", .{arg});
}

/// `rig run f.rig a b`: the words after the file are the program's, so
/// the error writes the command with `--` before them.
fn programArgsFirst(path: []const u8, rest: []const []const u8) noreturn {
    std.debug.print("error: unexpected argument `{s}`; a program's arguments go after `--`: `rig run {s} --", .{ rest[0], path });
    for (rest) |a| {
        if (!eql(a, "--")) std.debug.print(" {s}", .{a});
    }
    std.debug.print("`\nRun `rig --help` for usage.\n", .{});
    std.process.exit(2);
}

fn usageError(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("error: " ++ fmt ++ "\nRun `rig --help` for usage.\n", args);
    std.process.exit(2);
}

fn fatal(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print(fmt ++ "\n", args);
    if (program_pending) notRun("rig failed", .{});
    std.process.exit(1);
}

/// `rig run` and `rig test` exit with the program's own status only once
/// the program has started; any failure before that, rig's own, Zig's, or
/// in starting the program, prints `rig: the program did not run` and
/// exits with this status. So a test harness can tell a program that ran
/// from one that never did.
const not_run_status: u8 = 125;

/// The environment variable naming the file `rig run` and `rig test`
/// create once the program has started: a caller's evidence it ran.
const run_started_var = "RIG_RUN_STARTED";

/// The environment variable naming the file a program that `rig run` or
/// `rig test` builds creates as it starts: rig's own evidence, a fresh
/// path for each attempt.
const program_started_var = "RIG_PROGRAM_STARTED";

/// Set while `rig run` or `rig test` builds and starts a checked program:
/// a failure now means the program did not run.
var program_pending = false;

fn notRun(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("error: rig: the program did not run: " ++ fmt ++ "\n", args);
    std.process.exit(not_run_status);
}

/// Print to stdout, unbuffered past this call.
fn printOut(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    writer.interface.print(fmt, args) catch {};
    writer.interface.flush() catch {};
}

/// `rig tokens`: the token stream on stdout; a lexer error ends it with a
/// diagnostic on stderr and exit status 1.
fn dumpTokens(io: std.Io, path: []const u8, source: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    const w = &writer.interface;
    var lexer = rig.Lexer.init(source);
    var lines: diag.Lines = .{ .source = source };
    var i: u32 = 0;
    while (true) : (i += 1) {
        const tok = lexer.next();
        const lc = lines.at(tok.pos);
        try w.print("{d:4} {d}:{d} {s:15} \"{s}\"\n", .{ i, lc.line, lc.col, @tagName(tok.cat), lexer.base.text(tok) });
        if (tok.cat == .eof) break;
        if (tok.cat == .err) {
            try w.flush();
            var err_buffer: [4096]u8 = undefined;
            var err_writer = std.Io.File.stderr().writerStreaming(io, &err_buffer);
            try diag.write(&.{.{ .severity = .@"error", .pos = tok.pos, .end = rig.endOf(&lexer.base, tok), .message = lexer.err.message() }}, source, path, &err_writer.interface);
            try err_writer.interface.flush();
            std.process.exit(1);
        }
    }
    try w.flush();
}

/// Print the parse tree (`raw`: grammar output only) or the semantic IR.
fn printTree(allocator: std.mem.Allocator, io: std.Io, path: []const u8, source: []const u8, stage: enum { raw, semantic }) !void {
    var p = parser.Parser.init(allocator, source);
    defer p.deinit();
    const tree = switch (stage) {
        .raw => p.parseTree(),
        .semantic => p.parseProgram(),
    } catch |err| switch (err) {
        error.ParseError => {
            var buffer: [4096]u8 = undefined;
            var writer = std.Io.File.stderr().writerStreaming(io, &buffer);
            try diag.write(&.{p.diagnostic()}, source, path, &writer.interface);
            try diag.write(p.moreDiagnostics(), source, path, &writer.interface);
            if (p.unclosedBracket()) |note| try diag.write(&.{note}, source, path, &writer.interface);
            try writer.interface.flush();
            std.process.exit(1);
        },
        else => return err,
    };

    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    try rig.writeTree(tree, source, &writer.interface);
    try writer.interface.writeAll("\n");
    try writer.interface.flush();
}

/// `rig check --fixes=json`: check the program as `rig check` does, and
/// print every error as one JSON document on stdout
/// (`ModuleGraph.writeFixesJson`); exit 1 if there are errors.
fn checkFixes(allocator: std.mem.Allocator, io: std.Io, env: Env, path: []const u8, with_tests: bool) !void {
    var graph = modules.ModuleGraph.init(allocator, io);
    defer graph.deinit();
    graph.std_dir = env.get("RIG_STD");
    const at = try graph.rootOf(path);
    graph.with_tests = with_tests or at.tests;
    try graph.loadRoot(at.path);
    if (!graph.hasErrors()) try graph.decide();
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    try graph.writeFixesJson(&writer.interface, build_options.version);
    try writer.interface.flush();
    if (graph.hasErrors()) std.process.exit(1);
}

/// `rig check --fixes=rules`: each rule of the fix-it table, its id,
/// kind, and the text that ends its error, a line each, tab-separated.
fn printFixRules(io: std.Io) !void {
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    for (fixits.rows) |r| try writer.interface.print("{s}\t{s}\t{s}\n", .{ r.id, @tagName(r.kind), r.says });
    try writer.interface.flush();
}

/// `rig check --facts`: the root module's IR as flat facts, one per
/// line (see `BaseParser.writeFacts` in the generated parser):
///
///   (node ID KIND START END)   every node the parser built, with its span
///   (role ID ROLE CHILD...)    each non-empty role: a node id, `leaf POS
///                              LEN`, or `tag NAME`
fn printFacts(io: std.Io, m: *const modules.Module) !void {
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    try m.parser.base.writeFacts(&writer.interface, m.ir);
    try writer.interface.flush();
}

/// Load and check the project rooted at `path`, with the root's test
/// files, if it is a directory module, when `with_tests`; print every
/// diagnostic and exit 1 if there are errors. With `.module`, a file of a
/// directory module is checked as its module (`ModuleGraph.rootOf`), as
/// `rig check` checks it.
/// With `times`, add each pass's time to it and print them after the
/// diagnostics.
fn loadProject(allocator: std.mem.Allocator, io: std.Io, env: Env, path: []const u8, root: Root, with_tests: bool, profiled: bool, times: ?*timing.Timing) !modules.ModuleGraph {
    return (try loadChecked(allocator, io, env, path, root, with_tests, profiled, times)) orelse std.process.exit(1);
}

/// What a path names as the root: the file or directory itself, or for
/// `rig check`, the module the file is part of; for `rig test std.NAME`,
/// the path is that name (`Options.std_module`).
const Root = enum { path, module, std_module };

/// The program at `path`, checked, or `null` when the checkers reject it,
/// once its diagnostics are on stderr; `profiled` when it is built
/// optimized by a profile (`ModuleGraph.profiled`).
fn loadChecked(allocator: std.mem.Allocator, io: std.Io, env: Env, path: []const u8, root: Root, with_tests: bool, profiled: bool, times: ?*timing.Timing) !?modules.ModuleGraph {
    const t0 = timing.start(times);
    var graph = modules.ModuleGraph.init(allocator, io);
    errdefer graph.deinit();
    graph.std_dir = env.get("RIG_STD");
    graph.timing = times;
    graph.profiled = profiled;
    if (root == .std_module) {
        graph.with_tests = with_tests;
        try graph.loadStdRoot(path["std.".len..]);
    } else {
        const at: modules.ModuleGraph.Root = if (root == .module) try graph.rootOf(path) else .{ .path = path };
        graph.with_tests = with_tests or at.tests;
        try graph.loadRoot(at.path);
    }

    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stderr().writerStreaming(io, &buffer);
    if (!graph.hasErrors()) try graph.decide();
    try graph.writeAllDiagnostics(&writer.interface);
    try writer.interface.flush();
    const failed = graph.hasErrors();
    if (times) |t| {
        try t.write(&writer.interface, @intCast(@max(t0.?.durationTo(t.now()).nanoseconds, 0)));
        try writer.interface.flush();
    }
    if (failed) {
        graph.deinit();
        return null;
    }
    return graph;
}

/// `rig emit`: the root module's Zig on stdout; the whole package
/// (imports and runtime) is written to the output directory.
fn emitCommand(allocator: std.mem.Allocator, io: std.Io, env: Env, path: []const u8, profiled: bool) !void {
    var graph = try loadProject(allocator, io, env, path, .path, false, profiled, null);
    defer graph.deinit();
    const pkg = try emitPackage(allocator, env, &graph, .{ .pgo = profiled, .places = !profiled });
    const dir = try outputDir(allocator, env, graph.root(), false);
    try writePackage(allocator, io, dir, pkg.files.items);

    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    try writer.interface.writeAll((try emit.placeSites(allocator, pkg.root_source)).zig);
    try writer.interface.flush();
    std.debug.print("note: the package (every module and the runtime, {s}) is in {s}\n", .{ emit.runtime_filename, dir });
    // Not in any file of the package, but in what `run` and `build` hand Zig.
    if (pkg.links_libc) std.debug.print("note: Zig links it with libc (-lc)\n", .{});
}

/// `rig run`, `build`, and `test`: emit the package and hand it to Zig.
/// Zig's own errors name the emitted files; any other failure of `run`
/// or `test` is the program's.
fn buildCommand(allocator: std.mem.Allocator, io: std.Io, env: Env, opts: Options, pgo_tools: ?pgo.Tools) !void {
    // A caller's RIG_RUN_STARTED is cleared first, and created only once
    // the program has started, so it never outlives a failure.
    if (opts.command != .build) if (env.get(run_started_var)) |path| {
        std.Io.Dir.cwd().deleteFile(io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => notRun("cannot clear RIG_RUN_STARTED `{s}`: {s}", .{ path, @errorName(err) }),
        };
    };
    var graph = try loadProject(allocator, io, env, opts.path, if (opts.std_module) .std_module else .path, opts.command == .@"test", opts.pgo, null);
    defer graph.deinit();
    if (opts.command != .@"test" and !declaresMain(graph.root())) fatal("{s}:1:1: error: no `sub main()` to run", .{graph.root().display});
    program_pending = opts.command != .build;
    const split = splitCount(opts, &graph);
    if (split > 1) try units.decide(allocator, &graph, split);
    const seeded = opts.command == .run and (opts.seed != null or env.get("RIG_SEED") != null);
    // A program `rig run` builds starts by creating the file
    // RIG_PROGRAM_STARTED names; `rig test`'s driver is its root instead.
    var pkg = try emitPackage(allocator, env, &graph, .{ .places = opts.mode == .debug and !opts.strip, .hook = opts.command == .run, .pgo = opts.pgo, .seeded = seeded, .tests = opts.command == .@"test", .units = split });
    pkg.strip = opts.strip;
    // The frame warning reads each function's frame by its name
    // (`warnFrames`), and a stripped executable names none.
    if (opts.strip and opts.mode != .debug) std.debug.print("note: `--strip` leaves out the names of the program's functions, so this build warns of no frame larger than a page: build without it to see those warnings\n", .{});
    const root = if (opts.command == .@"test") test_driver else graph.root().out_basename;
    if (opts.command == .@"test") try pkg.files.append(allocator, .{ .path = test_driver, .contents = try testDriver(allocator, env, &graph) });
    if (split > 1) try splitFiles(allocator, env, &graph, &pkg.files, root, if (opts.command == .@"test") pkg.files.getLast().contents else pkg.root_source, split);

    const zig = env.zig();
    const verb = if (opts.command == .build) "build-exe" else "run";
    const flag = opts.mode.zigFlag();
    const release = try pkg.zigFlags(allocator, opts.mode, env);
    const libc: []const []const u8 = if (pkg.links_libc) &.{"-lc"} else &.{};
    // The package's directory, and Zig's cache for building it, which
    // keeps each package's builds apart from every other package's.
    var dir: []const u8 = undefined;
    var zig_cache: []const u8 = undefined;
    if (env.get("RIG_BUILD_STORE")) |store| {
        zig_cache = try storeEntry(allocator, io, store, try std.mem.concat(allocator, []const u8, &.{ &.{ zig, verb, flag }, release, &.{ if (pkg.links_libc) "-lc" else "", root } }), pkg.files.items);
        dir = try std.fs.path.join(allocator, &.{ zig_cache, "package" });
        try writeFile(io, try std.fs.path.join(allocator, &.{ zig_cache, "used" }), "");
    } else {
        dir = try outputDir(allocator, env, graph.root(), seeded);
        zig_cache = try std.fs.path.join(allocator, &.{ dir, ".zig-cache" });
    }
    // A package in the cache home is held, under a shared lock, and
    // marked used before it is written; then old ones go.
    const in_cache_home = env.get("RIG_BUILD_STORE") == null and env.get("RIG_OUT_DIR") == null;
    const home = if (in_cache_home) try cacheHome(allocator, env) else null;
    if (home) |h| {
        tagCacheHome(io, h);
        holdPackage(allocator, io, dir);
    }
    try writePackage(allocator, io, dir, pkg.files.items);
    if (home) |h| trimCache(allocator, io, h, std.fs.path.basename(dir), cacheCap(env));

    const root_zig = try std.fs.path.join(allocator, &.{ dir, root });
    const out = opts.out_path orelse graph.root().name;
    const emit_bin: []const []const u8 = if (opts.command == .build) &.{try allocator.print("-femit-bin={s}", .{out})} else &.{};
    const program_args: []const []const u8 = if (opts.command == .run) opts.program_args else &.{};
    const dashes: []const []const u8 = if (program_args.len > 0) &.{"--"} else &.{};
    const relocs: []const []const u8 = if (opts.bolt) bolt.zig_args else &.{};
    if (pgo_tools) |tools| {
        if (builtin.os.tag == .linux and pkg.links_libc) fatal("error: `--pgo` builds a program that links no C library, and Zig links this one with libc (-lc)", .{});
        try pgo.build(allocator, io, tools, .{
            .zig = zig,
            .flags = try std.mem.concat(allocator, []const u8, &.{ &.{flag}, release }),
            .cache = zig_cache,
            .root = root_zig,
            .out = out,
            .link = relocs,
            .work = try std.fs.path.join(allocator, &.{ dir, "pgo" }),
            .seal = sealTrained,
            .apart = if (pkg.keepsCodeApart()) keepCodeApart else null,
            .reach = checkCodeReach,
        }, opts.program_args, opts.pgo_profile);
        if (pkg.writesDsym()) writeDsym(allocator, io, out);
        if (home) |h| recordSize(allocator, io, h, dir);
        warnFrames(allocator, io, &graph, out);
        return;
    }
    // A split build is linked from its units' objects, and `rig run`
    // runs the executable it writes beside the package.
    var run_argv: ?[]const []const u8 = null;
    if (pkg.units > 1 or pkg.keepsCodeApart()) {
        const exe = if (opts.command == .build) out else try std.fs.path.join(allocator, &.{ dir, "__rig_split" });
        if (pkg.units > 1)
            try buildSplit(allocator, io, env, opts.mode, dir, zig_cache, &pkg, exe)
        else
            try buildApart(allocator, io, env, opts.mode, dir, zig_cache, &pkg, root_zig, exe);
        if (home) |h| recordSize(allocator, io, h, dir);
        if (opts.command == .build) {
            if (opts.mode != .debug) warnFrames(allocator, io, &graph, out);
            return;
        }
        run_argv = try std.mem.concat(allocator, []const u8, &.{ &.{exe}, program_args });
    }
    const argv = run_argv orelse try std.mem.concat(allocator, []const u8, &.{ &.{ zig, verb, flag }, release, &.{ "--cache-dir", zig_cache, root_zig }, emit_bin, libc, relocs, dashes, program_args });
    if (opts.command == .build) {
        // `zig build-exe` keeps no cache of its own for an output it is
        // told to write: the same build again copies the executable the
        // last one kept (`keptBuild`), and Zig is not run.
        const zig_args = try std.mem.concat(allocator, []const u8, &.{ &.{ zig, verb, flag }, release, &.{ "--cache-dir", zig_cache, root_zig }, libc, relocs });
        const kept = try keptBuild(allocator, io, env, zig_cache, opts.mode, out, zig_args, pkg.files.items);
        if (kept) |k| if (reuseBuild(allocator, io, k, out)) {
            if (home) |h| recordSize(allocator, io, h, dir);
            if (opts.mode != .debug) warnFrames(allocator, io, &graph, out);
            return;
        };
        const objects_before = if (kept != null) zigObjects(allocator, io, zig_cache) else &.{};
        const code = try runZig(io, argv);
        if (code == 0) if (kept) |k| keepBuild(allocator, io, k, out, zig_cache, objects_before);
        if (home) |h| recordSize(allocator, io, h, dir);
        if (code == 0) {
            if (opts.mode != .debug) warnFrames(allocator, io, &graph, out);
            return;
        }
        std.debug.print("note: emitted Zig is in {s}\n", .{dir});
        std.process.exit(code);
    }

    // The program creates `started`, a fresh path for each attempt, as it
    // starts (`rig.start` in the runtime): the evidence that the status
    // `zig run` returns is the program's and not Zig's. The program sees
    // RIG_PROGRAM_STARTED, never the caller's RIG_RUN_STARTED, so a `rig
    // run` it starts in turn cannot touch the caller's file.
    var environ = try env.map.clone(allocator);
    _ = environ.swapRemove(run_started_var);
    const started_dir = if (env.get("RIG_BUILD_STORE") != null)
        try std.fs.path.join(allocator, &.{ std.fs.path.dirname(zig_cache).?, ".started" })
    else
        dir;
    std.Io.Dir.cwd().createDirPath(io, started_dir) catch |err| notRun("cannot create `{s}`: {s}", .{ started_dir, @errorName(err) });
    // The seed a deterministic run takes: `--seed`, or for `rig test`
    // the caller's RIG_SEED, else 1; `--seeds=k` runs seeds 1 to k in
    // turn, stopping at the first run that fails.
    const testing = opts.command == .@"test";
    const first_seed: ?u64 = opts.seed orelse if (opts.seeds != null) 1 else if (testing) (if (env.get("RIG_SEED")) |v| std.fmt.parseInt(u64, v, 10) catch 1 else 1) else null;
    const last_seed: ?u64 = opts.seeds orelse first_seed;
    var seed = first_seed;
    while (true) : (seed = seed.? + 1) {
        if (seed) |s| try environ.put("RIG_SEED", try allocator.print("{d}", .{s}));
        try runStarted(allocator, io, env, &environ, argv, started_dir, home, dir, zig_cache, root);
        if (seed == null or seed.? >= last_seed.?) return;
    }
}

/// How many units to build the program as: `--units=N` as given, else
/// one unless it is a debug build (`units.count`), which Zig builds with
/// LLVM on one core (`Mode.releaseFlags`). A split release runs slower,
/// its calls between units not inlined.
fn splitCount(opts: Options, graph: *const modules.ModuleGraph) u16 {
    if (opts.units) |n| return n;
    if (opts.mode != .debug or opts.command == .check) return 1;
    return units.count(graph, std.Thread.getCpuCount() catch 1);
}

/// Build a split package (`splitFiles`) into the executable `exe`: every
/// unit at once, each a `zig build-obj` with a Zig cache of its own, then
/// the entry linked with their objects, each unit's compile run under
/// `RIG_UNIT_LAUNCHER` when it is set (`Env.unitLauncher`) and the link
/// not. An executable kept from the same package is copied instead
/// (`keptBuild`). A unit Zig fails shows its
/// errors, the first that failed; each unit's are in the package.
fn buildSplit(allocator: std.mem.Allocator, io: std.Io, env: Env, mode: Mode, dir: []const u8, zig_cache: []const u8, pkg: *const Package, exe: []const u8) !void {
    const zig = env.zig();
    const flag = mode.zigFlag();
    const release = try pkg.zigFlags(allocator, mode, env);
    const libc: []const []const u8 = if (pkg.links_libc) &.{"-lc"} else &.{};
    const objects = try allocator.alloc([]const u8, pkg.units);
    for (objects, 0..) |*o, k| o.* = try std.fs.path.join(allocator, &.{ dir, try allocator.print("__rig_unit_{d}.o", .{k}) });
    // A program built to be preempted on arm64 macOS links its objects
    // with their program sections kept apart (`keepCodeApart`).
    const linked = if (!pkg.keepsCodeApart()) objects else try allocator.alloc([]const u8, pkg.units);
    if (pkg.keepsCodeApart()) for (linked, 0..) |*o, k| {
        o.* = try std.fs.path.join(allocator, &.{ dir, try allocator.print("__rig_unit_{d}-apart.o", .{k}) });
    };
    const entry = try std.fs.path.join(allocator, &.{ dir, "__rig_entry.zig" });
    const link = try std.mem.concat(allocator, []const u8, &.{ &.{ zig, "build-exe", flag }, release, &.{ "--cache-dir", zig_cache, entry }, linked, libc });
    const lock = lockObjects(allocator, io, zig_cache);
    defer if (lock) |f| f.close(io);
    const kept = try keptBuild(allocator, io, env, zig_cache, mode, exe, link, pkg.files.items);
    if (kept) |k| if (reuseBuild(allocator, io, k, exe)) return if (pkg.writesDsym()) keepDsym(allocator, io, exe);

    Ending.watch();
    const launcher = try env.unitLauncher(allocator);
    const children = try allocator.alloc(std.process.Child, pkg.units);
    const logs = try allocator.alloc([]const u8, pkg.units);
    for (children, logs, objects, 0..) |*child, *log, object, k| {
        log.* = try std.fs.path.join(allocator, &.{ dir, try allocator.print("__rig_unit_{d}.log", .{k}) });
        const file = try std.Io.Dir.cwd().createFile(io, log.*, .{});
        defer file.close(io);
        const unit_cache = try std.fs.path.join(allocator, &.{ zig_cache, try allocator.print("u{d}", .{k}) });
        const argv = try std.mem.concat(allocator, []const u8, &.{ launcher, &.{ zig, "build-obj", flag }, release, &.{ "--cache-dir", unit_cache, try std.fs.path.join(allocator, &.{ dir, try allocator.print("__rig_unit_{d}.zig", .{k}) }), try allocator.print("-femit-bin={s}", .{object}) }, libc });
        child.* = std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .{ .file = file }, .stderr = .{ .file = file } }) catch |err| switch (err) {
            error.FileNotFound => if (launcher.len > 0)
                fatal("error: cannot run `{s}`, the command RIG_UNIT_LAUNCHER names", .{launcher[0]})
            else
                fatal("error: cannot run `{s}`: install Zig 0.17 and put it on PATH, or set ZIG", .{zig}),
            else => return err,
        };
    }
    var failed: ?usize = null;
    for (children, 0..) |*child, k| {
        const ok = switch (try child.wait(io)) {
            .exited => |code| code == 0,
            else => false,
        };
        if (!ok and failed == null) failed = k;
    }
    if (failed) |k| {
        const text = std.Io.Dir.cwd().readFileAlloc(io, logs[k], allocator, .limited(1 << 24)) catch "";
        std.debug.print("{s}note: unit {d} of a split build failed; the emitted Zig is in {s}\n", .{ text, k, dir });
        std.process.exit(1);
    }
    // A program preempted on arm64 macOS is linked from its objects as Zig
    // wrote them, and where its code lies written in (`linkSealed`).
    if (pkg.seals() and try linkSealed(allocator, io, dir, try std.mem.concat(allocator, []const u8, &.{ &.{ zig, "build-exe", flag }, release, &.{ "--cache-dir", zig_cache, entry }, objects, libc }), exe, objects)) {
        if (kept) |k| keepBuild(allocator, io, k, exe, zig_cache, &.{});
        return;
    }
    if (pkg.keepsCodeApart()) for (objects, linked) |object, apart| try keepCodeApart(allocator, io, object, apart);
    const code = try runZig(io, try std.mem.concat(allocator, []const u8, &.{ link, &.{try allocator.print("-femit-bin={s}", .{exe})} }));
    if (code != 0) {
        std.debug.print("note: emitted Zig is in {s}\n", .{dir});
        std.process.exit(code);
    }
    // Past the reach, a debug build is linked again from the objects as
    // Zig wrote them, without preemption (`pastReach`).
    var apart = pkg.keepsCodeApart();
    if (apart) if (pastReach(allocator, io, env, mode, exe)) |past| {
        try relink(allocator, io, dir, try std.mem.concat(allocator, []const u8, &.{ &.{ zig, "build-exe", flag }, release, &.{ "--cache-dir", zig_cache, entry }, objects, libc }), exe, past);
        apart = false;
    };
    if (apart and pkg.writesDsym()) writeDsym(allocator, io, exe);
    if (kept) |k| keepBuild(allocator, io, k, exe, zig_cache, &.{});
}

/// Link `exe` again by `link`, its objects as Zig wrote them, for a
/// debug build past the reach (`pastReach`), and say so. The executable
/// linked apart goes first, so a failed link leaves none whose far calls
/// land in the wrong code.
fn relink(allocator: std.mem.Allocator, io: std.Io, dir: []const u8, link: []const []const u8, exe: []const u8, past: Past) !void {
    std.Io.Dir.cwd().deleteFile(io, exe) catch {};
    const code = try runZig(io, try std.mem.concat(allocator, []const u8, &.{ link, &.{try allocator.print("-femit-bin={s}", .{exe})} }));
    if (code != 0) {
        std.debug.print("note: emitted Zig is in {s}\n", .{dir});
        std.process.exit(code);
    }
    past.note(exe);
}

/// Link `exe` by `link`, from `objects` as Zig wrote them, the program's
/// section folded into `__text`, where Zig's linker makes the stubs that
/// carry a call past an arm64 call's reach; then write where the
/// program's code lies (`macho_seal.seal`), for the runtime to find
/// (`sched.CodeWord`). False, with a note, when it cannot be found: the
/// caller links the objects with their sections kept apart
/// (`keepCodeApart`) instead.
fn linkSealed(allocator: std.mem.Allocator, io: std.Io, dir: []const u8, link: []const []const u8, exe: []const u8, objects: []const []const u8) !bool {
    const code = try runZig(io, try std.mem.concat(allocator, []const u8, &.{ link, &.{try allocator.print("-femit-bin={s}", .{exe})} }));
    if (code != 0) {
        std.Io.Dir.cwd().deleteFile(io, exe) catch {};
        std.debug.print("note: emitted Zig is in {s}\n", .{dir});
        std.process.exit(code);
    }
    _ = macho_seal.seal(allocator, io, exe, objects) catch |err| {
        const why = switch (err) {
            error.NoSymbols => "the executable names no functions",
            error.NoProgramCode => "none of the program's functions is in `__text`",
            error.UnnamedCode => "code with no name of its own follows one of the program's functions",
            error.TooManyRanges => std.fmt.comptimePrint("its code lies in more than {d} runs, one for each unit and more where the linker's stubs fall among them", .{macho_seal.max_code_ranges}),
            error.NoCodeWord => "it has no section `__DATA,__rig_word` holding the runtime's word",
            error.UnknownSignature => "its signature is not the linker's ad hoc one, or does not hold",
            error.NotMachO => "it is not a 64-bit Mach-O executable",
            else => @errorName(err),
        };
        std.debug.print("note: `bin/rig` could not write where the program's code lies in `{s}`: {s}; so it is linked with its section apart, where it is preempted only if its code spans at most 128 MiB\n", .{ exe, why });
        return false;
    };
    // An earlier build's `.dSYM` is for other code; the stabs hold the lines.
    dropDsym(allocator, io, exe);
    return true;
}

/// The lock a split or kept-apart build (`buildSplit`, `buildApart`)
/// holds, exclusively, from the check for a kept executable to its link:
/// `ZIG_CACHE/rig-objects.lock`. Two builds of one package write the same
/// object files in its directory, and Zig on Linux replaces an object by
/// deleting it before renaming the new one in, so one build's link could
/// find gone the object another is writing. The build that waits copies
/// the executable the first kept (`reuseBuild`). Null, and the build runs
/// unlocked, where the lock cannot be taken.
fn lockObjects(allocator: std.mem.Allocator, io: std.Io, zig_cache: []const u8) ?std.Io.File {
    std.Io.Dir.cwd().createDirPath(io, zig_cache) catch return null;
    const path = std.fs.path.join(allocator, &.{ zig_cache, "rig-objects.lock" }) catch return null;
    const f = openLock(io, std.Io.Dir.cwd(), path) orelse return null;
    f.lock(io, .exclusive) catch {
        f.close(io);
        return null;
    };
    return f;
}

/// Build a package built to be preempted on arm64 macOS into the
/// executable `exe`: its root `root_zig` compiled to one object by `zig
/// build-obj`, the object's program section kept apart
/// (`keepCodeApart`), and the copy linked. An executable kept from the
/// same package is copied instead (`keptBuild`).
fn buildApart(allocator: std.mem.Allocator, io: std.Io, env: Env, mode: Mode, dir: []const u8, zig_cache: []const u8, pkg: *const Package, root_zig: []const u8, exe: []const u8) !void {
    const zig = env.zig();
    const flag = mode.zigFlag();
    const release = try pkg.zigFlags(allocator, mode, env);
    const libc: []const []const u8 = if (pkg.links_libc) &.{"-lc"} else &.{};
    const object = try std.fs.path.join(allocator, &.{ dir, "__rig_program.o" });
    const apart = try std.fs.path.join(allocator, &.{ dir, "__rig_program-apart.o" });
    const compile = try std.mem.concat(allocator, []const u8, &.{ &.{ zig, "build-obj", flag }, release, &.{ "--cache-dir", zig_cache, root_zig, try allocator.print("-femit-bin={s}", .{object}) }, libc });
    const link = try std.mem.concat(allocator, []const u8, &.{ &.{ zig, "build-exe", flag }, release, &.{ "--cache-dir", zig_cache, apart }, libc });
    const lock = lockObjects(allocator, io, zig_cache);
    defer if (lock) |f| f.close(io);
    const kept = try keptBuild(allocator, io, env, zig_cache, mode, exe, try std.mem.concat(allocator, []const u8, &.{ compile, link }), pkg.files.items);
    if (kept) |k| if (reuseBuild(allocator, io, k, exe)) return if (pkg.writesDsym()) keepDsym(allocator, io, exe);
    for ([_][]const []const u8{ compile, link }, 0..) |argv, step| {
        if (step == 1 and pkg.seals() and try linkSealed(allocator, io, dir, try std.mem.concat(allocator, []const u8, &.{ &.{ zig, "build-exe", flag }, release, &.{ "--cache-dir", zig_cache, object }, libc }), exe, &.{object})) {
            if (kept) |k| keepBuild(allocator, io, k, exe, zig_cache, &.{});
            return;
        }
        if (step == 1) try keepCodeApart(allocator, io, object, apart);
        const code = try runZig(io, if (step == 0) argv else try std.mem.concat(allocator, []const u8, &.{ argv, &.{try allocator.print("-femit-bin={s}", .{exe})} }));
        if (code != 0) {
            std.debug.print("note: emitted Zig is in {s}\n", .{dir});
            std.process.exit(code);
        }
    }
    // Past the reach, a debug build is linked again from the object as
    // Zig wrote it, without preemption (`pastReach`).
    if (pastReach(allocator, io, env, mode, exe)) |past|
        try relink(allocator, io, dir, try std.mem.concat(allocator, []const u8, &.{ &.{ zig, "build-exe", flag }, release, &.{ "--cache-dir", zig_cache, object }, libc }), exe, past)
    else if (pkg.writesDsym()) writeDsym(allocator, io, exe);
    if (kept) |k| keepBuild(allocator, io, k, exe, zig_cache, &.{});
}

/// Write `exe.dSYM` beside an executable whose program section was kept
/// apart (`keepCodeApart`). Zig's linker gives each function there a data
/// symbol's stab, not a function's, so Zig's stack traces, which read the
/// stabs, find no line for the program's own frames; `dsymutil`, from
/// Apple's command-line tools, writes debug information that holds them,
/// and the traces read a `.dSYM` beside the executable first. Without the
/// tools a note says so once, and traces show those frames without lines.
/// `writeDsym` for an executable copied from a kept build (`reuseBuild`):
/// only when no `.dSYM` beside it is for the same image, by the Mach-O
/// UUID the linker gave it, which the copy keeps.
fn keepDsym(allocator: std.mem.Allocator, io: std.Io, exe: []const u8) void {
    // One linked again past the reach (`pastReach`) has its stabs.
    if (codeSpan(allocator, io, exe) == null) return dropDsym(allocator, io, exe);
    const dwarf = std.fmt.allocPrint(allocator, "{s}.dSYM/Contents/Resources/DWARF/{s}", .{ exe, std.fs.path.basename(exe) }) catch return writeDsym(allocator, io, exe);
    const have = machoUuid(allocator, io, dwarf) orelse return writeDsym(allocator, io, exe);
    const want = machoUuid(allocator, io, exe) orelse return writeDsym(allocator, io, exe);
    if (!std.mem.eql(u8, &have, &want)) writeDsym(allocator, io, exe);
}

/// Remove the `.dSYM` an earlier build wrote beside `exe`, linked again
/// past the reach (`pastReach`): it is for other code, and the stabs of
/// `exe` hold the lines.
fn dropDsym(allocator: std.mem.Allocator, io: std.Io, exe: []const u8) void {
    std.Io.Dir.cwd().deleteTree(io, std.fmt.allocPrint(allocator, "{s}.dSYM", .{exe}) catch return) catch {};
}

/// The UUID of the Mach-O file at `path` (`LC_UUID`), or null.
fn machoUuid(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ?[16]u8 {
    const macho = std.macho;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(1 << 32)) catch return null;
    if (bytes.len < @sizeOf(macho.mach_header_64)) return null;
    const header = std.mem.bytesToValue(macho.mach_header_64, bytes[0..@sizeOf(macho.mach_header_64)]);
    if (header.magic != macho.MH_MAGIC_64) return null;
    var at: usize = @sizeOf(macho.mach_header_64);
    for (0..header.ncmds) |_| {
        if (at + @sizeOf(macho.load_command) > bytes.len) return null;
        const lc = std.mem.bytesToValue(macho.load_command, bytes[at..][0..@sizeOf(macho.load_command)]);
        if (lc.cmd == .UUID and at + @sizeOf(macho.uuid_command) <= bytes.len)
            return std.mem.bytesToValue(macho.uuid_command, bytes[at..][0..@sizeOf(macho.uuid_command)]).uuid;
        at += lc.cmdsize;
    }
    return null;
}

fn writeDsym(allocator: std.mem.Allocator, io: std.Io, exe: []const u8) void {
    const r = std.process.run(allocator, io, .{
        .argv = &.{ "dsymutil", exe },
        .stdout_limit = .limited(1 << 16),
        .stderr_limit = .limited(1 << 16),
    }) catch |err| {
        if (err == error.FileNotFound) std.debug.print("note: no dsymutil (Apple's command-line tools): a panic's trace shows no line for the program's own code\n", .{});
        return;
    };
    if (!r.term.success()) std.debug.print("note: dsymutil failed on `{s}`: a panic's trace may show no line for the program's own code\n{s}", .{ exe, r.stderr });
}

/// Copy the Mach-O object `object` to `apart` with its program section
/// (`__TEXT,__rig_text`, `rig.preempt_section`) marked as holding no
/// instructions. Zig's linker puts every section of instructions in
/// `__TEXT,__text`, and one marked so in a section of its own, still in
/// the segment of code: where the runtime finds the code a signal may
/// stop a task in (`sched.findCode`). An object with no such section
/// is copied as it is. Zig makes no stub that carries a call past an
/// arm64 call's reach for such a section, so an executable linked from
/// the copy whose code spans more is linked again from `object`, or
/// rejected (`pastReach`).
fn keepCodeApart(allocator: std.mem.Allocator, io: std.Io, object: []const u8, apart: []const u8) !void {
    const macho = std.macho;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, object, allocator, .unlimited) catch |err|
        fatal("error: cannot read `{s}`: {s}", .{ object, @errorName(err) });
    const bad = "error: `{s}` is not a 64-bit Mach-O object";
    if (bytes.len < @sizeOf(macho.mach_header_64)) fatal(bad, .{object});
    const header = std.mem.bytesToValue(macho.mach_header_64, bytes[0..@sizeOf(macho.mach_header_64)]);
    if (header.magic != macho.MH_MAGIC_64) fatal(bad, .{object});
    var at: usize = @sizeOf(macho.mach_header_64);
    for (0..header.ncmds) |_| {
        if (at + @sizeOf(macho.load_command) > bytes.len) fatal(bad, .{object});
        const lc = std.mem.bytesToValue(macho.load_command, bytes[at..][0..@sizeOf(macho.load_command)]);
        if (lc.cmd == .SEGMENT_64) {
            const seg = std.mem.bytesToValue(macho.segment_command_64, bytes[at..][0..@sizeOf(macho.segment_command_64)]);
            var s = at + @sizeOf(macho.segment_command_64);
            for (0..seg.nsects) |_| {
                if (s + @sizeOf(macho.section_64) > bytes.len) fatal(bad, .{object});
                const raw = bytes[s..][0..@sizeOf(macho.section_64)];
                var sect = std.mem.bytesToValue(macho.section_64, raw);
                if (eql(sect.segName(), "__TEXT") and eql(sect.sectName(), "__rig_text")) {
                    sect.flags = macho.S_REGULAR;
                    @memcpy(raw, std.mem.asBytes(&sect));
                }
                s += @sizeOf(macho.section_64);
            }
        }
        at += lc.cmdsize;
    }
    try writeFile(io, apart, bytes);
}

/// How far an arm64 call (`bl`) reaches either way: 128 MiB.
/// `RIG_TEST_CALL_REACH`, a count of bytes read only here, lowers it, and
/// never raises it, for test/cli/preempt_reach.sh, where a small program
/// is then past it; a build under it is kept apart from others
/// (`keptBuild`). `--pgo`, always a release, ignores it.
const call_reach: u64 = 128 << 20;

fn callReach(env: Env) u64 {
    const value = env.get("RIG_TEST_CALL_REACH") orelse return call_reach;
    return @min(std.fmt.parseInt(u64, value, 10) catch call_reach, call_reach);
}

/// A debug build past the reach (`pastReach`): the bytes from its first
/// code to the end of its program's section, constants between included,
/// and the reach.
const Past = struct {
    span: u64,
    reach: u64,

    /// Once it is linked again from the objects as Zig wrote them.
    fn note(past: Past, exe: []const u8) void {
        std.debug.print("note: `{s}`'s code and constants span {d} MiB, past the {d} MiB an arm64 call reaches, so it is built without preemption: its tasks yield at their waiting points, not in the middle of a computation\n", .{ exe, past.span >> 20, past.reach >> 20 });
    }
};

/// Whether `exe`, linked from objects whose program section was kept
/// apart (`keepCodeApart`), is to be linked again from the objects as
/// Zig wrote them (`relink`): when its code spans more than an arm64
/// call reaches (`callReach`). Zig's linker carries a call farther through a stub it
/// makes only for a section marked as holding instructions, which the
/// program's section is not, so such a call would land in the wrong
/// code. A debug build is linked again, with a note: Zig then folds the
/// section into `__text` and makes its stubs, and with no `__rig_text`
/// the runtime finds no code to stop a task in (`sched.findCode`); a
/// signal leaves the yield check owed, which the task pays at its next
/// waiting point. A release build fails, and `exe` is removed.
/// Within the reach no call needs a stub. An executable with no program
/// section passes.
fn pastReach(allocator: std.mem.Allocator, io: std.Io, env: Env, mode: Mode, exe: []const u8) ?Past {
    const span = codeSpan(allocator, io, exe) orelse return null;
    const reach = callReach(env);
    if (span <= reach) return null;
    if (mode == .debug) {
        dropDsym(allocator, io, exe);
        return .{ .span = span, .reach = reach };
    }
    failPastReach(io, exe, span, reach);
}

fn failPastReach(io: std.Io, exe: []const u8, span: u64, reach: u64) noreturn {
    std.Io.Dir.cwd().deleteFile(io, exe) catch {};
    fatal("error: `{s}`'s code and constants span {d} MiB, more than the {d} MiB an arm64 call reaches; Zig's macOS linker cannot carry a call from a preempted program's code that far, so it is not built. A debug build of it runs without preemption, and Linux builds it", .{ exe, span >> 20, reach >> 20 });
}

/// `pastReach` for a `--pgo` build, always a release: it fails past
/// the reach.
fn checkCodeReach(allocator: std.mem.Allocator, io: std.Io, exe: []const u8) void {
    const span = codeSpan(allocator, io, exe) orelse return;
    if (span > call_reach) failPastReach(io, exe, span, call_reach);
}

/// The bytes from the first to the end of the last section of code in
/// the Mach-O executable `exe`'s `__TEXT` segment, the program's section
/// (`__rig_text`) among them; null when it has no program section or
/// cannot be read.
fn codeSpan(allocator: std.mem.Allocator, io: std.Io, exe: []const u8) ?u64 {
    const macho = std.macho;
    const f = std.Io.Dir.cwd().openFile(io, exe, .{}) catch return null;
    defer f.close(io);
    var head: [@sizeOf(macho.mach_header_64)]u8 = undefined;
    if ((f.readPositionalAll(io, &head, 0) catch return null) != head.len) return null;
    const header = std.mem.bytesToValue(macho.mach_header_64, &head);
    if (header.magic != macho.MH_MAGIC_64) return null;
    const cmds = allocator.alloc(u8, header.sizeofcmds) catch return null;
    defer allocator.free(cmds);
    if ((f.readPositionalAll(io, cmds, head.len) catch return null) != cmds.len) return null;
    const code = macho.S_ATTR_PURE_INSTRUCTIONS | macho.S_ATTR_SOME_INSTRUCTIONS;
    var low: u64 = std.math.maxInt(u64);
    var high: u64 = 0;
    var apart = false;
    var at: usize = 0;
    for (0..header.ncmds) |_| {
        if (at + @sizeOf(macho.load_command) > cmds.len) return null;
        const lc = std.mem.bytesToValue(macho.load_command, cmds[at..][0..@sizeOf(macho.load_command)]);
        if (lc.cmd == .SEGMENT_64 and at + @sizeOf(macho.segment_command_64) <= cmds.len) {
            const seg = std.mem.bytesToValue(macho.segment_command_64, cmds[at..][0..@sizeOf(macho.segment_command_64)]);
            var s = at + @sizeOf(macho.segment_command_64);
            if (eql(seg.segName(), "__TEXT")) for (0..seg.nsects) |_| {
                if (s + @sizeOf(macho.section_64) > cmds.len) return null;
                const sect = std.mem.bytesToValue(macho.section_64, cmds[s..][0..@sizeOf(macho.section_64)]);
                const program = eql(sect.sectName(), "__rig_text");
                apart = apart or program;
                if (program or sect.flags & code != 0) {
                    low = @min(low, sect.addr);
                    high = @max(high, sect.addr +| sect.size);
                }
                s += @sizeOf(macho.section_64);
            };
        }
        at += lc.cmdsize;
    }
    return if (apart) high - low else null;
}

/// Run the program `rig run` or `rig test` built, by `argv`, with
/// `environ`, until it is seen to start (`program_started_var`); exit
/// with its status when it fails, and return when it succeeds.
fn runStarted(allocator: std.mem.Allocator, io: std.Io, env: Env, environ: *std.process.Environ.Map, argv: []const []const u8, started_dir: []const u8, home: ?[]const u8, dir: []const u8, zig_cache: []const u8, root: []const u8) !void {
    var attempt: u32 = 0;
    while (true) : (attempt += 1) {
        var name: [8]u8 = undefined;
        io.random(&name);
        const started = try std.fs.path.join(allocator, &.{ started_dir, try allocator.print(".started-{x}", .{&name}) });
        try environ.put(program_started_var, started);
        const ended = try runZigReport(io, argv, environ);
        const code = ended.code;
        const ran = if (std.Io.Dir.cwd().statFile(io, started, .{})) |st| st.kind == .file else |_| false;
        std.Io.Dir.cwd().deleteFile(io, started) catch {};
        if (home) |h| recordSize(allocator, io, h, dir);
        if (ran) {
            if (env.get(run_started_var)) |path| try writeFile(io, path, "");
            // A status above 128 may be the program's own; this says a
            // signal ended it (a Rig panic aborts, after its report), but
            // an interrupt, which whoever pressed Ctrl-C knows of.
            if (ended.signal) |sig| if (sig != @backingInt(std.posix.SIG.INT)) std.debug.print("error: rig: the program was killed by signal {d}\n", .{sig});
            if (code == 0) return;
            std.process.exit(code);
        }
        // A store entry whose manifests outlived the binary they name
        // (`h/` with no `o/*/<root>` executable, as an interrupted delete
        // leaves) sends Zig to run a binary that is gone: drop the
        // manifests so Zig builds again, once.
        if (attempt == 0 and env.get("RIG_BUILD_STORE") != null and exists(io, zig_cache, "h") and !hasBinary(allocator, io, zig_cache, root[0 .. root.len - ".zig".len])) {
            std.Io.Dir.cwd().deleteTree(io, try std.fs.path.join(allocator, &.{ zig_cache, "h" })) catch {};
            continue;
        }
        notRun("`zig run` exited with status {d}, and the program left no sign that it started", .{code});
    }
}

/// `rig batch build [--release] DIR FILE...` builds every
/// program into one executable, `DIR/bin`, with one Zig compile and one
/// copy of the runtime: each program's root module goes to `DIR/pN` (`N`
/// its place among the files), every other file of its package to
/// `DIR/s/`, where programs that share a file share one copy
/// (`placeBatchFiles`), the runtime once to `DIR/rig/runtime.zig` as the
/// Zig module `rig`, and `DIR/main.zig` starts program `N` when its
/// first argument is `N`, handing the program the rest. A file the
/// checkers reject, with no `sub main()`, or whose errors carry fields
/// (whose glue the root names), is left out, with a note on stderr. `DIR/programs` lists the programs built,
/// `N<TAB>FILE` a line. The status is Zig's, or 1 when no program could
/// be built. `DIR/inputs` holds a hash of every file of the batch, how
/// Zig builds it, and which Zig (`zigIdentity`): when it matches and
/// `DIR/bin` is there, the batch is built already, and Zig is not run
/// (`zig build-exe` keeps no cache of its own for an output it is told
/// to write). With `RIG_BUILD_STORE` set, the batch builds instead in
/// the store's entry named by that hash, and `DIR/bin` is a link to the
/// entry's executable, so a batch any checkout has built is not built
/// again.
///
/// `rig batch run DIR N` runs program `N` of that executable as `rig run`
/// runs a program: its status, and RIG_RUN_STARTED created only once it
/// has started.
fn batchCommand(allocator: std.mem.Allocator, io: std.Io, env: Env, args: []const []const u8) !u8 {
    const what = if (args.len > 0) args[0] else "";
    if (eql(what, "run")) {
        if (args.len != 3) usageError("`rig batch run` takes a directory and a program's number", .{});
        return batchRun(allocator, io, env, args[1], args[2]);
    }
    if (!eql(what, "build")) usageError("`rig batch` is `rig batch build` or `rig batch run`", .{});
    var mode: Mode = .debug;
    var preempt = false;
    // `--keys`: print each program's build key and build nothing
    // (`programKey`).
    var keys_only = false;
    var i: usize = 1;
    while (i < args.len and args[i].len > 1 and args[i][0] == '-') : (i += 1) {
        if (eql(args[i], "--release") or eql(args[i], "--release=safe")) {
            mode = .safe;
        } else if (std.mem.startsWith(u8, args[i], "--release=")) {
            releaseError(args[i]);
        } else if (eql(args[i], "--preempt")) {
            preempt = preempt_host;
        } else if (eql(args[i], "--keys")) {
            keys_only = true;
        } else usageError("unknown option `{s}`", .{args[i]});
    }
    if (args.len < i + 2) usageError("`rig batch build` takes a directory and at least one .rig file", .{});
    const dir = args[i];
    const files = args[i + 1 ..];

    var list: std.Io.Writer.Allocating = .init(allocator);
    var root: std.Io.Writer.Allocating = .init(allocator);
    try root.writer.print(
        \\const std = @import("std");
        \\const rig = @import("{s}");
        \\
        \\pub const panic = rig.panic;
        \\pub const std_options = rig.std_options;
        \\
    , .{emit.runtime_module});
    try root.writer.writeAll("\nconst programs = .{\n");
    var site_programs: std.Io.Writer.Allocating = .init(allocator);
    var links_libc = false;
    var makes_tasks = false;
    var makes_actors = false;
    var reads: Reads = .{};
    var largest_frame: u64 = 0;
    var built: usize = 0;
    var inputs = std.crypto.hash.sha2.Sha256.init(.{});
    hashPart(&inputs, "rig batch 3");
    hashPart(&inputs, if (preempt) "preempt" else "checks");
    // Every program's files, each at its place in the batch
    // (`placeBatchFiles`).
    var placed: std.ArrayList(PackageFile) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    // With `--keys`, each program's own part of its key, or null for one
    // the batch leaves out.
    const own_keys = try allocator.alloc(?[32]u8, files.len);
    @memset(own_keys, null);
    for (files, 0..) |file, n| {
        var graph = (loadChecked(allocator, io, env, file, .path, false, false, null) catch |err| {
            std.debug.print("error: cannot load `{s}`: {s}\n", .{ file, @errorName(err) });
            continue;
        }) orelse continue;
        defer graph.deinit();
        if (!declaresMain(graph.root())) {
            std.debug.print("{s}:1:1: error: no `sub main()` to run\n", .{graph.root().display});
            continue;
        }
        // A program whose errors carry fields has glue of its own
        // (`__rig_errors.zig`), which the runtime reads from the root, so
        // it is built alone.
        if (declaresErrorFields(&graph)) {
            std.debug.print("{s}:1:1: note: errors that carry fields: built alone, not in a batch\n", .{graph.root().display});
            continue;
        }
        const pkg = try emitPackage(allocator, env, &graph, .{ .batch = true });
        // A preempted batch's one runtime preempts every program in it,
        // so a program that keeps its yield checks (local tasks) is built
        // alone.
        if (preempt and makesTasks(&graph) and !pkg.preempting) {
            std.debug.print("{s}:1:1: note: local tasks: built alone, not in a preempted batch\n", .{graph.root().display});
            continue;
        }
        if (keys_only) {
            var h = std.crypto.hash.sha2.Sha256.init(.{});
            hashPart(&h, "rig batch program 1");
            hashPart(&h, if (pkg.preempting) "preempting" else "");
            hashPart(&h, if (pkg.links_libc) "libc" else "");
            for (pkg.files.items) |f| {
                hashPart(&h, f.path);
                hashPart(&h, f.contents);
                hashPart(&h, if (f.module) "module" else "");
            }
            var d: [32]u8 = undefined;
            h.final(&d);
            own_keys[n] = d;
        }
        links_libc = links_libc or pkg.links_libc;
        makes_tasks = makes_tasks or makesTasks(&graph);
        makes_actors = makes_actors or makesActors(&graph);
        reads = reads.with(readsOf(&graph));
        largest_frame = @max(largest_frame, largestFrame(&graph));
        const sub = try allocator.print("p{d}", .{n});
        try placeBatchFiles(allocator, sub, graph.root().out_basename, pkg.files.items, &placed, &seen);
        try list.writer.print("{d}\t{s}\n", .{ n, file });
        try root.writer.print("    .{{ {d}, @import(\"{s}/{s}\") }},\n", .{ n, sub, graph.root().out_basename });
        try site_programs.writer.print(" @import(\"{s}/{s}\"),", .{ sub, graph.root().out_basename });
        built += 1;
    }
    if (built == 0 and !keys_only) {
        std.debug.print("error: rig batch: no program to build\n", .{});
        return 1;
    }
    try root.writer.writeAll("};\n");
    // The programs whose sites a failure's trace reads (`rig.siteTables`).
    try root.writer.print("\npub const " ++ decl(.site_programs) ++ " = .{{{s} }};\n", .{site_programs.written()});
    // One runtime serves the batch: it runs tasks if any program makes them.
    var config = env.rootConfig(true, null, false, .{});
    config.tasks = makes_tasks;
    if (makes_tasks) config.task_guard = sema.taskGuard(largest_frame);
    config.preempt = makes_tasks and preempt;
    config.actors = makes_actors;
    config.since_start = reads.since_start;
    config.memory = reads.memory;
    try config.write(&root.writer);
    try root.writer.print(
        \\
        \\// The first argument names the program; it sees the others, after
        \\// the executable's path, as `rig run` would give them. A program whose
        \\// `main` returns an Int exits with it, as it does alone.
        \\pub fn main(init: std.process.Init.Minimal) u8 {{
        \\    const argv = init.args.vector;
        \\    if (argv.len < 2) {{
        \\        std.debug.print("error: rig batch: name a program of this batch by its number\n", .{{}});
        \\        std.process.exit(2);
        \\    }}
        \\    const id = std.mem.span(argv[1]);
        \\    const n = std.fmt.parseInt(usize, id, 10) catch std.math.maxInt(usize);
        \\    const own = std.heap.page_allocator.alloc([*:0]const u8, argv.len - 1) catch std.process.exit(2);
        \\    own[0] = argv[0];
        \\    @memcpy(own[1..], argv[2..]);
        \\    var program_init = init;
        \\    program_init.args.vector = own;
        \\    inline for (programs) |p| {{
        \\        if (p[0] == n) {{
        \\            const status = p[1].main(program_init);
        \\            return if (@TypeOf(status) == void) 0 else status;
        \\        }}
        \\    }}
        \\    std.debug.print("error: rig batch: no program `{{s}}` in this batch\n", .{{id}});
        \\    std.process.exit(2);
        \\}}
        \\
    , .{});
    if (keys_only) return programKeys(allocator, io, env, files, own_keys, config, mode, preempt, links_libc);
    const package = try std.mem.concat(allocator, PackageFile, &.{ placed.items, &runtime_files, &.{.{ .path = "main.zig", .contents = root.written() }} });
    try writePackage(allocator, io, dir, &.{.{ .path = "programs", .contents = list.written() }});

    const bin = try std.fs.path.join(allocator, &.{ dir, "bin" });
    // A Zig that cannot say what it is (`zigIdentity`) builds every time.
    const zig_identity = zigIdentity(allocator, io, env);
    for (package) |f| {
        hashPart(&inputs, f.path);
        hashPart(&inputs, f.contents);
    }
    for ([_][]const u8{ env.zig(), zig_identity orelse "", mode.zigFlag(), if (links_libc) "-lc" else "" }) |part| hashPart(&inputs, part);
    for (mode.releaseFlags(env)) |part| hashPart(&inputs, part);
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    inputs.final(&digest);
    const hex = std.fmt.bytesToHex(digest, .lower);
    // With a store, the batch builds in the store's entry for that hash,
    // which holds the package (`package/`), Zig's cache, the executable,
    // and `inputs`, written once it is built; `DIR/bin` links to its
    // executable. Every checkout that builds the same batch shares the
    // one build, and an exclusive lock on the entry's `lock` makes the
    // others wait for it rather than build it again.
    const store = env.get("RIG_BUILD_STORE");
    const home = if (store) |path| try std.fs.path.join(allocator, &.{ try storeRoot(allocator, io, path), &hex }) else dir;
    const package_dir = if (store != null) try std.fs.path.join(allocator, &.{ home, "package" }) else dir;
    const entry_bin = try std.fs.path.join(allocator, &.{ home, "bin" });
    const inputs_path = try std.fs.path.join(allocator, &.{ home, "inputs" });
    // A failed build leaves no executable, so `batch run` never runs an
    // older batch's.
    if (store != null) removeBin(io, bin);
    var lock: ?std.Io.File = null;
    defer if (lock) |f| f.close(io);
    if (store != null) {
        std.Io.Dir.cwd().createDirPath(io, home) catch |err| fatal("error: cannot create `{s}`: {s}", .{ home, @errorName(err) });
        lock = openLock(io, std.Io.Dir.cwd(), try std.fs.path.join(allocator, &.{ home, package_lock }));
        if (lock) |f| f.lock(io, .exclusive) catch {};
        try writeFile(io, try std.fs.path.join(allocator, &.{ home, "used" }), "");
    }
    const built_from = std.Io.Dir.cwd().readFileAlloc(io, inputs_path, allocator, .limited(hex.len + 1)) catch "";
    const reused = zig_identity != null and std.mem.eql(u8, built_from, &hex) and exists(io, home, "bin");
    if (!reused) {
        std.Io.Dir.cwd().deleteFile(io, inputs_path) catch {};
        removeBin(io, entry_bin);
        try writePackage(allocator, io, package_dir, package);
        pruneShared(allocator, io, package_dir, package);
        const libc: []const []const u8 = if (links_libc) &.{"-lc"} else &.{};
        const zig_cache = if (store != null) home else try std.fs.path.join(allocator, &.{ dir, ".zig-cache" });
        const modules_args: []const []const u8 = &.{ "--dep", emit.runtime_module, try allocator.print("-Mroot={s}", .{try std.fs.path.join(allocator, &.{ package_dir, "main.zig" })}), try allocator.print("-M{s}={s}", .{ emit.runtime_module, try std.fs.path.join(allocator, &.{ package_dir, emit.runtime_filename }) }) };
        // A preempted batch on arm64 macOS is built as a preempted program
        // is (`buildApart`): an object with x15 reserved, whose program
        // section is kept apart, then linked.
        if (preempt and makes_tasks and builtin.os.tag == .macos) {
            const flags = try std.mem.concat(allocator, []const u8, &.{ mode.releaseFlags(env), &.{"-mcpu=native+reserve_x15"} });
            const object = try std.fs.path.join(allocator, &.{ package_dir, "__rig_program.o" });
            const apart = try std.fs.path.join(allocator, &.{ package_dir, "__rig_program-apart.o" });
            const compile = try std.mem.concat(allocator, []const u8, &.{ &.{ env.zig(), "build-obj", mode.zigFlag() }, flags, &.{ "--cache-dir", zig_cache, try allocator.print("-femit-bin={s}", .{object}) }, libc, modules_args });
            var code = try runZig(io, compile);
            if (code != 0) return code;
            const sealed_link = try std.mem.concat(allocator, []const u8, &.{ &.{ env.zig(), "build-exe", mode.zigFlag() }, flags, &.{ "--cache-dir", zig_cache, object }, libc });
            if (try linkSealed(allocator, io, package_dir, sealed_link, entry_bin, &.{object})) {
                if (zig_identity != null) try writeFile(io, inputs_path, &hex);
                if (store != null) std.Io.Dir.cwd().symLinkAtomic(io, entry_bin, bin, .{}) catch |err| fatal("error: cannot link `{s}` to `{s}`: {s}", .{ bin, entry_bin, @errorName(err) });
                return 0;
            }
            try keepCodeApart(allocator, io, object, apart);
            code = try runZig(io, try std.mem.concat(allocator, []const u8, &.{ &.{ env.zig(), "build-exe", mode.zigFlag() }, flags, &.{ "--cache-dir", zig_cache, apart, try allocator.print("-femit-bin={s}", .{entry_bin}) }, libc }));
            if (code != 0) return code;
            // Past the reach, a debug batch is linked again from the
            // object as Zig wrote it, without preemption (`pastReach`).
            if (pastReach(allocator, io, env, mode, entry_bin)) |past| {
                // The executable linked apart goes first, so a failed link
                // leaves none for `batch run`.
                removeBin(io, entry_bin);
                code = try runZig(io, try std.mem.concat(allocator, []const u8, &.{ &.{ env.zig(), "build-exe", mode.zigFlag() }, flags, &.{ "--cache-dir", zig_cache, object, try allocator.print("-femit-bin={s}", .{entry_bin}) }, libc }));
                if (code != 0) return code;
                past.note(entry_bin);
            } else writeDsym(allocator, io, entry_bin);
        } else {
            const argv = try std.mem.concat(allocator, []const u8, &.{
                &.{ env.zig(), "build-exe", mode.zigFlag() },
                mode.releaseFlags(env),
                &.{ "--cache-dir", zig_cache, try allocator.print("-femit-bin={s}", .{entry_bin}) },
                libc,
                modules_args,
            });
            const code = try runZig(io, argv);
            if (code != 0) return code;
        }
        if (zig_identity != null) try writeFile(io, inputs_path, &hex);
    }
    if (store != null) std.Io.Dir.cwd().symLinkAtomic(io, entry_bin, bin, .{}) catch |err| fatal("error: cannot link `{s}` to `{s}`: {s}", .{ bin, entry_bin, @errorName(err) });
    return 0;
}

/// `rig batch build --keys`: each program's build key, printed as
/// `N<TAB>KEY<TAB>FILE`, `-` for KEY when the batch leaves the program out
/// (it is built alone, or not at all). A key is a hash of everything the
/// batch's build reads for that program: its own emitted files (every
/// module, shim, and embedded file `emitPackage` gives it), the runtime's
/// files, the batch's runtime configuration (which the batch's other
/// programs choose too: tasks, actors, preemption), the build mode and its
/// flags, whether libc is linked, and the Zig that builds it
/// (`zigIdentity`, which names the host). Two keys alike mean the program
/// is compiled from the same input by the same Zig; what is not in the
/// key, how `rig batch run` runs a program, is src/main.zig's, which
/// tools/fast-core hashes beside it.
fn programKeys(allocator: std.mem.Allocator, io: std.Io, env: Env, files: []const []const u8, own_keys: []const ?[32]u8, config: RootConfig, mode: Mode, preempt: bool, links_libc: bool) !u8 {
    var shared = std.crypto.hash.sha2.Sha256.init(.{});
    hashPart(&shared, "rig batch keys 1");
    hashPart(&shared, if (preempt) "preempt" else "checks");
    for (runtime_files) |f| {
        hashPart(&shared, f.path);
        hashPart(&shared, f.contents);
    }
    var conf: std.Io.Writer.Allocating = .init(allocator);
    try config.write(&conf.writer);
    hashPart(&shared, conf.written());
    hashPart(&shared, zigIdentity(allocator, io, env) orelse "no zig identity");
    hashPart(&shared, env.zig());
    hashPart(&shared, mode.zigFlag());
    for (mode.releaseFlags(env)) |part| hashPart(&shared, part);
    hashPart(&shared, if (links_libc) "-lc" else "");
    var out: std.Io.Writer.Allocating = .init(allocator);
    for (files, own_keys, 0..) |file, own, n| {
        if (own) |k| {
            var h = shared;
            hashPart(&h, &k);
            var d: [32]u8 = undefined;
            h.final(&d);
            try out.writer.print("{d}\t{s}\t{s}\n", .{ n, &std.fmt.bytesToHex(d, .lower), file });
        } else try out.writer.print("{d}\t-\t{s}\n", .{ n, file });
    }
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(io, &buffer);
    try writer.interface.writeAll(out.written());
    try writer.interface.flush();
    return 0;
}

fn removeBin(io: std.Io, bin: []const u8) void {
    std.Io.Dir.cwd().deleteFile(io, bin) catch |err| switch (err) {
        error.FileNotFound => {},
        else => fatal("error: cannot remove `{s}`: {s}", .{ bin, @errorName(err) }),
    };
}

/// Remove what an older batch left in `dir/s/` that `package` no longer
/// places there (`placeBatchFiles`); a failure leaves it, unused.
fn pruneShared(allocator: std.mem.Allocator, io: std.Io, dir: []const u8, package: []const PackageFile) void {
    const shared = std.fs.path.join(allocator, &.{ dir, "s" }) catch return;
    var d = std.Io.Dir.cwd().openDir(io, shared, .{ .iterate = true }) catch return;
    defer d.close(io);
    var old: std.ArrayList([]const u8) = .empty;
    var it = d.iterate();
    next: while (it.next(io) catch null) |e| {
        for (package) |f| {
            if (f.path.len > 2 + e.name.len and std.mem.startsWith(u8, f.path, "s/") and std.mem.startsWith(u8, f.path[2..], e.name) and f.path[2 + e.name.len] == '/') continue :next;
        }
        old.append(allocator, allocator.dupe(u8, e.name) catch return) catch return;
    }
    for (old.items) |name| d.deleteTree(io, name) catch {};
}

/// Where `rig build` keeps the executable it built, so that the same
/// build again copies it and does not run Zig:
/// `ZIG_CACHE/rig-build/MODE/HASH/NAME`, NAME the output's file name,
/// which Zig signs an executable with on macOS, and HASH a hash of every
/// file of the package, the Zig command but its output, NAME, and Zig
/// itself (`zigIdentity`). It is used while the object files its build
/// left are there (`keepBuild`, `reuseBuild`). Each mode keeps its last
/// build. Null when Zig cannot say what it is: then every build runs Zig.
fn keptBuild(allocator: std.mem.Allocator, io: std.Io, env: Env, zig_cache: []const u8, mode: Mode, out: []const u8, zig_args: []const []const u8, files: []const PackageFile) !?[]const u8 {
    const identity = zigIdentity(allocator, io, env) orelse return null;
    const name = std.fs.path.basename(out);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    const Part = struct {
        fn add(hash: *std.crypto.hash.sha2.Sha256, bytes: []const u8) void {
            var len: [8]u8 = undefined;
            std.mem.writeInt(u64, &len, bytes.len, .little);
            hash.update(&len);
            hash.update(bytes);
        }
    };
    Part.add(&h, "rig build kept 2");
    Part.add(&h, identity);
    for (zig_args) |arg| Part.add(&h, arg);
    Part.add(&h, name);
    // A build under the test's lower reach is never another's.
    if (env.get("RIG_TEST_CALL_REACH") != null) Part.add(&h, try allocator.print("reach {d}", .{callReach(env)}));
    for (files) |f| {
        Part.add(&h, f.path);
        Part.add(&h, f.contents);
    }
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    h.final(&digest);
    return try std.fs.path.join(allocator, &.{ zig_cache, "rig-build", @tagName(mode), &std.fmt.bytesToHex(digest[0..16], .lower), name });
}

/// Keep the executable a build wrote at `out` as `kept` (`keptBuild`),
/// in place of the mode's last one, with the list of the directories the
/// build left in the Zig cache's `tmp` (those not in `before`), in
/// `objects` beside it: on macOS an executable's debug information stays
/// in the object files there, which its stack traces read. A failure
/// only means the next build runs Zig.
fn keepBuild(allocator: std.mem.Allocator, io: std.Io, kept: []const u8, out: []const u8, zig_cache: []const u8, before: []const []const u8) void {
    const entry = std.fs.path.dirname(kept).?;
    const mode_dir = std.fs.path.dirname(entry).?;
    if (std.Io.Dir.cwd().openDir(io, mode_dir, .{ .iterate = true })) |d| {
        var dir = d;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |e| {
            if (!eql(e.name, std.fs.path.basename(entry))) dir.deleteTree(io, e.name) catch {};
        }
    } else |_| {}
    var objects: std.Io.Writer.Allocating = .init(allocator);
    new: for (zigObjects(allocator, io, zig_cache)) |name| {
        for (before) |old| if (eql(old, name)) continue :new;
        const path = std.fs.path.join(allocator, &.{ zig_cache, "tmp", name }) catch return;
        objects.writer.print("{s}\n", .{path}) catch return;
    }
    const list = std.fs.path.join(allocator, &.{ entry, "objects" }) catch return;
    var file = std.Io.Dir.cwd().createFileAtomic(io, list, .{ .make_path = true, .replace = true }) catch return;
    defer file.deinit(io);
    file.file.writeStreamingAll(io, objects.written()) catch return;
    file.replace(io) catch return;
    std.Io.Dir.cwd().copyFile(out, std.Io.Dir.cwd(), kept, io, .{}) catch {};
}

/// Copy the executable `rig build` kept (`keptBuild`) to `out`, replacing
/// it atomically, when it and every object directory its build left
/// (`keepBuild`) are still there: false if not.
fn reuseBuild(allocator: std.mem.Allocator, io: std.Io, kept: []const u8, out: []const u8) bool {
    const list = std.fs.path.join(allocator, &.{ std.fs.path.dirname(kept).?, "objects" }) catch return false;
    const objects = std.Io.Dir.cwd().readFileAlloc(io, list, allocator, .limited(1 << 20)) catch return false;
    var lines = std.mem.tokenizeScalar(u8, objects, '\n');
    while (lines.next()) |path| if (!isDirectory(io, path)) return false;
    std.Io.Dir.cwd().copyFile(kept, std.Io.Dir.cwd(), out, io, .{}) catch return false;
    return true;
}

/// The names in the Zig cache's `tmp`, where `zig build-exe` leaves the
/// object files of an executable it is told to write.
fn zigObjects(allocator: std.mem.Allocator, io: std.Io, zig_cache: []const u8) []const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    const tmp = std.fs.path.join(allocator, &.{ zig_cache, "tmp" }) catch return &.{};
    var d = std.Io.Dir.cwd().openDir(io, tmp, .{ .iterate = true }) catch return &.{};
    defer d.close(io);
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        names.append(allocator, allocator.dupe(u8, e.name) catch return names.items) catch return names.items;
    }
    return names.items;
}

/// What Zig says of itself, for the hash of a build rig keeps: `zig env`
/// (its version, executable, and library, the native target with the
/// system's version, and the variables it reads), the size, time, and
/// inode of its executable, and the host's name, so another Zig, even
/// one of the same version, another system, or another machine sharing
/// the directory never reuses a build. Null when Zig does not say.
fn zigIdentity(allocator: std.mem.Allocator, io: std.Io, env: Env) ?[]const u8 {
    const r = std.process.run(allocator, io, .{
        .argv = &.{ env.zig(), "env" },
        .stdout_limit = .limited(1 << 16),
        .stderr_limit = .limited(1 << 16),
    }) catch return null;
    if (!r.term.success()) return null;
    if (std.mem.indexOf(u8, r.stdout, ".version = \"") == null) return null;
    var id: std.Io.Writer.Allocating = .init(allocator);
    id.writer.writeAll(r.stdout) catch return null;
    const exe = ".zig_exe = \"";
    const at = std.mem.indexOf(u8, r.stdout, exe) orelse return null;
    const path = r.stdout[at + exe.len ..];
    const st = std.Io.Dir.cwd().statFile(io, path[0 .. std.mem.indexOfScalar(u8, path, '"') orelse return null], .{}) catch return null;
    id.writer.print("{d} {d} {d}\n", .{ st.size, st.mtime.nanoseconds, st.inode }) catch return null;
    if (builtin.os.tag != .windows) {
        const uts = std.posix.uname();
        id.writer.print("{s}\n", .{std.mem.sliceTo(&uts.nodename, 0)}) catch return null;
    }
    return id.written();
}

/// `rig batch run DIR N` (`batchCommand`).
fn batchRun(allocator: std.mem.Allocator, io: std.Io, env: Env, dir: []const u8, id: []const u8) !u8 {
    _ = std.fmt.parseInt(usize, id, 10) catch usageError("`{s}` is not a program's number", .{id});
    if (env.get(run_started_var)) |path| {
        std.Io.Dir.cwd().deleteFile(io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => notRun("cannot clear RIG_RUN_STARTED `{s}`: {s}", .{ path, @errorName(err) }),
        };
    }
    program_pending = true;
    const bin = try std.fs.path.join(allocator, &.{ dir, "bin" });
    _ = std.Io.Dir.cwd().statFile(io, bin, .{}) catch notRun("no batch executable `{s}`: run `rig batch build` first", .{bin});
    var environ = try env.map.clone(allocator);
    _ = environ.swapRemove(run_started_var);
    const started_dir = try std.fs.path.join(allocator, &.{ dir, ".started" });
    std.Io.Dir.cwd().createDirPath(io, started_dir) catch |err| notRun("cannot create `{s}`: {s}", .{ started_dir, @errorName(err) });
    var name: [8]u8 = undefined;
    io.random(&name);
    const started = try std.fs.path.join(allocator, &.{ started_dir, try allocator.print(".started-{x}", .{&name}) });
    try environ.put(program_started_var, started);
    const ended = try runZigReport(io, &.{ bin, id }, &environ);
    const ran = if (std.Io.Dir.cwd().statFile(io, started, .{})) |st| st.kind == .file else |_| false;
    std.Io.Dir.cwd().deleteFile(io, started) catch {};
    if (!ran) notRun("program {s} of `{s}` exited with status {d}, and left no sign that it started", .{ id, bin, ended.code });
    if (env.get(run_started_var)) |path| try writeFile(io, path, "");
    if (ended.signal) |sig| std.debug.print("error: rig: the program was killed by signal {d}\n", .{sig});
    return ended.code;
}

/// An executable `name` in any of the Zig cache's output directories.
fn hasBinary(allocator: std.mem.Allocator, io: std.Io, zig_cache: []const u8, name: []const u8) bool {
    const o = std.fs.path.join(allocator, &.{ zig_cache, "o" }) catch return false;
    var d = std.Io.Dir.cwd().openDir(io, o, .{ .iterate = true }) catch return false;
    defer d.close(io);
    var it = d.iterate();
    while (it.next(io) catch return false) |entry| {
        if (entry.kind != .directory) continue;
        const path = std.fs.path.join(allocator, &.{ entry.name, name }) catch return false;
        const st = d.statFile(io, path, .{}) catch continue;
        if (st.kind == .file) return true;
    }
    return false;
}

/// Whether `path` is an ELF file: an executable, for `rig build --bolt`.
fn isElf(io: std.Io, path: []const u8) bool {
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch return false;
    defer file.close(io);
    var head: [4]u8 = undefined;
    const n = file.readPositional(io, &.{&head}, 0) catch return false;
    return n == head.len and std.mem.eql(u8, &head, "\x7fELF");
}

fn isDirectory(io: std.Io, path: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return st.kind == .directory;
}

fn exists(io: std.Io, dir: []const u8, name: []const u8) bool {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&buffer, "{s}/{s}", .{ dir, name }) catch return false;
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

/// The module `rig test` builds: a driver next to the emitted ones that
/// runs the `__rig_tests` table of the root module only (see
/// `rig.runTests`); an imported module's tests are not emitted.
const test_driver = "__rig_test.zig";

fn testDriver(allocator: std.mem.Allocator, env: Env, graph: *modules.ModuleGraph) ![]const u8 {
    var driver: std.Io.Writer.Allocating = .init(allocator);
    const w = &driver.writer;
    try w.print(
        \\const rig = @import("{s}");
        \\
        \\pub const panic = rig.panic;
        \\pub const std_options = rig.std_options;
        \\
    , .{emit.runtime_filename});
    // The driver is the root, so it names the program's error glue.
    var config = env.rootConfig(true, taskGuardOf(graph), makesActors(graph), readsOf(graph));
    if (declaresErrorFields(graph)) config.error_glue = emit.errors_filename;
    try config.write(w);
    try w.writeAll(
        \\
        \\fn testsOf(comptime module: type) []const rig.Test {
        \\    return if (@hasDecl(module, "__rig_tests")) &module.__rig_tests else &.{};
        \\}
        \\
        \\pub fn main(init: @import("std").process.Init.Minimal) void {
        \\    rig.start(init);
        \\    rig.runTests(&.{
        \\
    );
    try w.print("        .{{ .module = \"\", .tests = testsOf(@import(\"{s}\")) }},\n", .{graph.root().out_basename});
    try w.writeAll("    });\n}\n");
    // The program whose sites a failure's trace reads (`rig.siteTables`).
    try w.print("\npub const " ++ decl(.site_programs) ++ " = .{{@import(\"{s}\")}};\n", .{graph.root().out_basename});
    return driver.written();
}

/// Run the Zig toolchain with inherited stdio; return its exit code (128 +
/// the signal number if a signal ended it).
fn runZig(io: std.Io, argv: []const []const u8) !u8 {
    return (try runZigReport(io, argv, null)).code;
}

const Ended = struct { code: u8, signal: ?u8 = null };

/// A request to end this process (SIGTERM or SIGHUP), as a test runner's
/// time limit sends one, passes on to the process `runZigReport` runs,
/// which would otherwise run on with no parent, and this process then
/// ends as the child does. One that comes before the child has started
/// reaches it as it starts. An interrupt (Ctrl-C) reaches the child from
/// the terminal, as it does this process: this process waits for the
/// child to end, which a program whose `main` can fail does by
/// canceling `main`, and is not ended by it first.
const Ending = struct {
    const signals = [_]std.posix.SIG{ .TERM, .HUP };
    var child: std.atomic.Value(std.posix.pid_t) = .init(0);
    var pending: std.atomic.Value(u32) = .init(0);

    fn watch() void {
        if (std.posix.Sigaction == void) return;
        const act: std.posix.Sigaction = .{
            .handler = .{ .handler = passOn },
            .mask = std.posix.sigemptyset(),
            .flags = 0,
        };
        for (signals) |sig| std.posix.sigaction(sig, &act, null);
        // A handler, unlike ignoring it, is reset in the child.
        const wait: std.posix.Sigaction = .{
            .handler = .{ .handler = waitForChild },
            .mask = std.posix.sigemptyset(),
            .flags = std.posix.SA.RESTART,
        };
        std.posix.sigaction(.INT, &wait, null);
    }

    fn waitForChild(_: std.posix.SIG) callconv(.c) void {}

    fn started(pid: std.posix.pid_t) void {
        child.store(pid, .seq_cst);
        const sig = pending.swap(0, .seq_cst);
        if (sig != 0) std.posix.kill(pid, @fromBackingInt(@intCast(sig))) catch {};
    }

    fn passOn(sig: std.posix.SIG) callconv(.c) void {
        if (child.load(.seq_cst) == 0) {
            pending.store(@intCast(@backingInt(sig)), .seq_cst);
            // The child started meanwhile, and `started` may have missed
            // the signal: whichever of the two takes it passes it on.
            const pid = child.load(.seq_cst);
            if (pid == 0 or pending.swap(0, .seq_cst) == 0) return;
            std.posix.kill(pid, sig) catch {};
            return;
        }
        std.posix.kill(child.load(.seq_cst), sig) catch {};
    }
};

/// Run the Zig toolchain with inherited stdio (and `environ`, when given,
/// as its environment); return its exit code and the signal that ended
/// it, if one did. For `zig run` (`environ` given) these are the
/// program's once it has started: Zig replaces itself with it.
fn runZigReport(io: std.Io, argv: []const []const u8, environ: ?*const std.process.Environ.Map) !Ended {
    // `zig run` for `rig run` and `rig test`: on macOS this process answers the child's crashes as
    // handled, so neither the user's nor the system's ReportCrash files one; a panic's message and
    // trace are on stderr already. Clearing the program's own handler would stop only the user's.
    // The child is compile and program in one process: a compiler crash in such a run files no
    // report either, though it still fails the run.
    var catcher: ?CrashCatcher = null;
    if (builtin.os.tag.isDarwin() and environ != null) catcher = CrashCatcher.start();
    Ending.watch();
    var child = std.process.spawn(io, .{
        .argv = argv,
        .environ_map = environ,
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
    }) catch |err| switch (err) {
        error.FileNotFound => fatal("error: cannot run `{s}`: install Zig 0.17 and put it on PATH, or set ZIG", .{argv[0]}),
        else => return err,
    };
    // This process's own handlers back: its own crashes are reported as ever.
    if (catcher) |*k| k.restore();
    if (child.id) |pid| Ending.started(pid);
    return switch (try child.wait(io)) {
        .exited => |code| .{ .code = code },
        .signal => |sig| .{ .code = 128 +| @as(u8, @truncate(@backingInt(sig))), .signal = @truncate(@backingInt(sig)) },
        else => .{ .code = 1 },
    };
}

extern "c" var mach_task_self_: c_uint;
extern "c" fn mach_port_allocate(task: c_uint, right: c_uint, name: *c_uint) c_int;
extern "c" fn mach_port_insert_right(task: c_uint, name: c_uint, poly: c_uint, poly_type: c_uint) c_int;
extern "c" fn task_get_exception_ports(task: c_uint, mask: c_uint, masks: [*]c_uint, count: *c_uint, ports: [*]c_uint, behaviors: [*]c_int, flavors: [*]c_int) c_int;
extern "c" fn task_set_exception_ports(task: c_uint, mask: c_uint, port: c_uint, behavior: c_int, flavor: c_int) c_int;
extern "c" fn mach_msg(msg: *anyopaque, option: c_int, send_size: c_uint, rcv_size: c_uint, rcv_name: c_uint, timeout: c_uint, notify: c_uint) c_int;
extern "c" var NDR_record: [8]u8;

/// macOS: answers the crashes of the processes this one starts as handled, so no crash report is
/// filed for them, by the user's ReportCrash or the system's. Their crash exceptions (EXC_CRASH,
/// EXC_CORPSE_NOTIFY) come to a port of this process's, which they inherit across spawn and exec,
/// and a thread replies to each. `restore` puts this process's own handlers back once the child
/// is started.
const CrashCatcher = struct {
    const mask: c_uint = (1 << 10) | (1 << 13);
    const max = 32;
    port: c_uint = 0,
    count: c_uint = max,
    masks: [max]c_uint = undefined,
    ports: [max]c_uint = undefined,
    behaviors: [max]c_int = undefined,
    flavors: [max]c_int = undefined,

    fn start() ?CrashCatcher {
        if (!builtin.os.tag.isDarwin()) return null;
        var k: CrashCatcher = .{};
        if (mach_port_allocate(mach_task_self_, 1, &k.port) != 0) return null; // MACH_PORT_RIGHT_RECEIVE
        if (mach_port_insert_right(mach_task_self_, k.port, k.port, 20) != 0) return null; // MACH_MSG_TYPE_MAKE_SEND
        if (task_get_exception_ports(mach_task_self_, mask, &k.masks, &k.count, &k.ports, &k.behaviors, &k.flavors) != 0) return null;
        const thread_state_none: c_int = if (builtin.cpu.arch == .x86_64) 13 else 5;
        if (task_set_exception_ports(mach_task_self_, mask, k.port, 1, thread_state_none) != 0) return null; // EXCEPTION_DEFAULT
        const t = std.Thread.spawn(.{ .stack_size = 64 * 1024 }, serve, .{k.port}) catch {
            k.restore();
            return null;
        };
        t.detach();
        return k;
    }

    fn restore(k: *const CrashCatcher) void {
        if (!builtin.os.tag.isDarwin()) return;
        for (0..k.count) |i| _ = task_set_exception_ports(mach_task_self_, k.masks[i], k.ports[i], k.behaviors[i], k.flavors[i]);
    }

    fn serve(port: c_uint) void {
        // mach_msg_header_t: bits, size, remote port, local port, voucher port, id.
        const Header = extern struct { bits: u32, size: u32, remote: u32, local: u32, voucher: u32, id: i32 };
        const Reply = extern struct { h: Header, ndr: [8]u8, ret: i32 };
        var req: [4096]u8 align(8) = undefined;
        while (true) {
            const h: *Header = @ptrCast(&req);
            if (mach_msg(&req, 2, 0, req.len, port, 0, 0) != 0) continue; // MACH_RCV_MSG
            // exception_raise's reply: handled (KERN_SUCCESS), so no one else is told.
            var rep: Reply = .{
                .h = .{ .bits = h.bits & 0x1f, .size = @sizeOf(Reply), .remote = h.remote, .local = 0, .voucher = 0, .id = h.id + 100 },
                .ndr = NDR_record,
                .ret = 0,
            };
            _ = mach_msg(&rep, 1, @sizeOf(Reply), 0, 0, 0, 0); // MACH_SEND_MSG
        }
    }
};

fn declaresMain(m: *const modules.Module) bool {
    return modules.declaresMain(m.source, m.ir);
}

const Package = struct {
    /// Every file of the package, by its path in the package directory:
    /// the runtime, each module, and the shims of the standard library.
    files: std.ArrayList(PackageFile),
    /// The root module's contents.
    root_source: []const u8,
    /// A module declares an `extern "c"`, which Zig links only with `-lc`.
    links_libc: bool,
    /// How many units it is built as (`PackageKind.units`).
    units: u16 = 1,
    /// It is built to be preempted by signal: it makes tasks and no local
    /// task, for a target with the preemption (`sched.preempt_built`).
    preempting: bool = false,
    /// `rig build --strip`: Zig leaves debug information out of every
    /// compile and of the link (`-fstrip`).
    strip: bool = false,

    /// The flags after the mode's for this package (`Mode.releaseFlags`);
    /// on arm64 macOS, for a package built to be preempted, x15
    /// reserved: the register the preemption trampoline returns by
    /// (`sched.preempt_built`); and `-fstrip` for a stripped build. Every
    /// Zig command of a build takes them, so each is in the name its
    /// executable is kept by (`keptBuild`).
    fn zigFlags(pkg: *const Package, allocator: std.mem.Allocator, mode: Mode, env: Env) ![]const []const u8 {
        const apart: []const []const u8 = if (pkg.keepsCodeApart()) &.{"-mcpu=native+reserve_x15"} else &.{};
        const strip: []const []const u8 = if (pkg.strip) &.{"-fstrip"} else &.{};
        return std.mem.concat(allocator, []const u8, &.{ mode.releaseFlags(env), apart, strip });
    }

    /// Whether it is linked as Zig wrote its objects and sealed
    /// (`linkSealed`): one built to be preempted on arm64 macOS, unless
    /// stripped, as the program's functions are found by their names.
    fn seals(pkg: *const Package) bool {
        return pkg.keepsCodeApart() and !pkg.strip;
    }

    /// Whether `rig build` writes a `.dSYM` beside the executable
    /// (`writeDsym`) when its program section is kept apart and it has
    /// debug information to hold: a `--pgo` build, or one whose seal
    /// failed (`linkSealed`). A sealed one needs none.
    fn writesDsym(pkg: *const Package) bool {
        return pkg.keepsCodeApart() and !pkg.strip;
    }

    /// Whether it is built to be preempted on arm64 macOS: compiled to
    /// objects whose program section `bin/rig` keeps apart before Zig
    /// links them (`keepCodeApart`).
    fn keepsCodeApart(pkg: *const Package) bool {
        return pkg.preempting and builtin.os.tag == .macos and builtin.cpu.arch == .aarch64;
    }
};

/// A file of a package; `module` for a module emit wrote with the marks
/// of its Rig places, which `writePackage` puts in its table
/// (`emit.placeSites`).
const PackageFile = struct { path: []const u8, contents: []const u8, module: bool = false };

/// The runtime's files, written beside every program's modules, or once
/// for a batch, whose programs import them as the module `rig`.
const runtime_files = [_]PackageFile{
    .{ .path = emit.runtime_filename, .contents = emit.runtime_source },
    .{ .path = emit.tasks_filename, .contents = emit.tasks_source },
    .{ .path = emit.sched_filename, .contents = emit.sched_source },
    .{ .path = emit.net_filename, .contents = emit.net_source },
    .{ .path = emit.alloc_filename, .contents = emit.alloc_source },
    .{ .path = emit.table_filename, .contents = emit.table_source },
    .{ .path = emit.ordered_filename, .contents = emit.ordered_source },
    .{ .path = emit.unordered_filename, .contents = emit.unordered_source },
    .{ .path = emit.arith_filename, .contents = emit.arith_source },
    .{ .path = emit.names_filename, .contents = emit.names_source },
    .{ .path = split_filename, .contents = split_source },
    .{ .path = code_word_filename, .contents = code_word_source },
} ++ fp_runtime_files;

/// The vendored float formatting and parsing (`emit.fp_files`).
const fp_runtime_files = blk: {
    var files: [emit.fp_files.len]PackageFile = undefined;
    for (emit.fp_files, &files) |f, *out| out.* = .{ .path = f.path, .contents = f.source };
    break :blk files;
};

/// Whether a program built here may be preempted by signal: on x86-64
/// Linux and arm64 macOS (`sched.preempt_built` decides for the build
/// itself, which a debug build for Linux, on Zig's own backend, is not).
/// Elsewhere a program keeps its yield checks.
const preempt_host = (builtin.cpu.arch == .x86_64 and builtin.os.tag == .linux) or (builtin.cpu.arch == .aarch64 and builtin.os.tag == .macos);

/// Module `m`'s files, each by its path from the package root: the
/// directory of the root module, which the program's own modules are
/// found under.
fn packageFile(allocator: std.mem.Allocator, graph: *const modules.ModuleGraph, m: *const modules.Module) !diag.File {
    const parts = try allocator.alloc(diag.Part, m.parts.len);
    for (m.parts, parts) |p, *out| out.* = .{ .start = p.start, .path = fromPackageRoot(graph, p.path) };
    return .{ .source = m.source, .path = fromPackageRoot(graph, m.display), .parts = parts };
}

/// `path` from the package root (`packageFile`), or as it is when it is
/// outside it.
fn fromPackageRoot(graph: *const modules.ModuleGraph, path: []const u8) []const u8 {
    const root = graph.import_dir orelse return path;
    if (root.len == 0 or std.mem.eql(u8, root, ".")) return path;
    if (path.len > root.len and std.mem.startsWith(u8, path, root) and path[root.len] == '/') return path[root.len + 1 ..];
    return path;
}

/// Some module of the program makes a task (`f(x)&`).
/// The most stack any large frame of the program may take
/// (`SemContext.large_frames`), or 0 when it has none.
fn largestFrame(graph: *const modules.ModuleGraph) u64 {
    var most: u64 = 0;
    for (graph.modules.items) |*m| {
        var it = m.sema.large_frames.valueIterator();
        while (it.next()) |b| most = @max(most, b.*);
    }
    return most;
}

/// The guard below each task's stack (`sema.taskGuard`), for a program
/// that makes tasks; null for one that makes none.
fn taskGuardOf(graph: *const modules.ModuleGraph) ?u64 {
    if (!makesTasks(graph)) return null;
    return sema.taskGuard(largestFrame(graph));
}

/// Where the program, or a std module it uses, first makes a local task
/// (`sema.Facts.local_tasks`): the root's first, then each module's.
fn firstLocalTask(graph: *modules.ModuleGraph) ?struct { path: []const u8, line: usize } {
    for (graph.modules.items) |*m| {
        var first: ?u32 = null;
        var it = m.sema.facts.local_tasks.valueIterator();
        while (it.next()) |t| first = @min(first orelse t.pos, t.pos);
        const pos = first orelse continue;
        const file: diag.File = .{ .source = m.source, .path = m.display, .parts = m.parts };
        const at = file.locate(pos);
        return .{ .path = at.path, .line = diag.lineCol(at.text, pos - at.start).line };
    }
    return null;
}

fn makesTasks(graph: *const modules.ModuleGraph) bool {
    for (graph.modules.items) |*m| if (m.sema.makes_tasks) return true;
    return false;
}

/// Whether some module declares an error member with fields: the program
/// then has error glue, which sizes every error's fields
/// (`emit.writeErrorGlue`); without it an error is its code alone.
fn declaresErrorFields(graph: *const modules.ModuleGraph) bool {
    for (graph.modules.items) |*m| if (sema.declaresErrorFields(m.sema)) return true;
    return false;
}

fn makesActors(graph: *const modules.ModuleGraph) bool {
    for (graph.modules.items) |*m| if (m.sema.makes_actors) return true;
    return false;
}

/// What the runtime keeps only for a program that reads it
/// (`sema.noteRuntimeRead`): the clock's reading as the program starts,
/// and the allocator's counts; and whether the program names
/// `task.set_worker_count`, so its workers start at its first task, not as `main`
/// starts.
const Reads = struct {
    since_start: bool = false,
    memory: bool = false,
    workers: bool = false,

    fn with(r: Reads, o: Reads) Reads {
        return .{ .since_start = r.since_start or o.since_start, .memory = r.memory or o.memory, .workers = r.workers or o.workers };
    }
};

fn readsOf(graph: *const modules.ModuleGraph) Reads {
    var r: Reads = .{};
    for (graph.modules.items) |*m| r = r.with(.{ .since_start = m.sema.reads_since_start, .memory = m.sema.reads_memory, .workers = m.sema.sets_workers });
    return r;
}

/// How `emitPackage` writes a package.
const PackageKind = struct {
    /// `rig run`: the root module names the file the program creates as
    /// it starts.
    hook: bool = false,
    /// `rig batch`: the modules import the runtime as the module the
    /// batch shares, which the package leaves out, and the batch's root
    /// declares the runtime's settings.
    batch: bool = false,
    /// `rig build --pgo`: the root module asks the runtime to write the
    /// profile as the program ends (src/pgo.zig).
    pgo: bool = false,
    /// `rig run` in a deterministic run (`--seed`, RIG_SEED), which stops
    /// no task by signal: the program keeps its yield checks.
    seeded: bool = false,
    /// `rig test`'s package, whose driver (`testDriver`) asks for no
    /// preemption, as `rig test` runs deterministically: its code is not
    /// kept apart, or the Mac's link would look for the word of a
    /// runtime that never reads it (`linkSealed`).
    tests: bool = false,
    /// A split build's count of units (`units.decide`), whose roots,
    /// entry, and error seed the package holds (`splitFiles`).
    units: u16 = 1,
    /// Whether the package is for a build that shows the Rig places of a
    /// failure's or a panic's trace, a debug one not stripped: each module
    /// carries its table of them (`emit.writeSiteTable`).
    places: bool = true,
};

/// Emit the runtime and every module. With `RIG_LEAK_TRACE` or
/// `RIG_SANITIZE` set, the root module asks the runtime for stack-trace
/// leak reports or the sanitizer; with `RIG_SANITIZE`, emit also poisons
/// hidden storage when its scope ends.
fn emitPackage(allocator: std.mem.Allocator, env: Env, graph: *modules.ModuleGraph, kind: PackageKind) !Package {
    const hook = kind.hook;
    const runtime_import = if (kind.batch) emit.runtime_module else emit.runtime_filename;
    var files: std.ArrayList(PackageFile) = .empty;
    if (!kind.batch) try files.appendSlice(allocator, &runtime_files);

    var root_source: []const u8 = "";
    var links_libc = false;
    var uses_symbols = false;
    var uses_chars = false;
    const tasks = makesTasks(graph);
    const task_guard = taskGuardOf(graph);
    const reads = readsOf(graph);
    const glue = declaresErrorFields(graph);
    // Preemption by signal, where it is built, for a program that makes
    // tasks and no local task: local tasks take turns at yield checks, as
    // every task does in a seeded run and in `rig test`.
    const preempting = preempt_host and tasks and !kind.seeded and !kind.tests and firstLocalTask(graph) == null;
    for (graph.modules.items, 0..) |*m, i| {
        var file_buffer: std.Io.Writer.Allocating = .init(allocator);
        var em = emit.Emitter.init(allocator, m.source, &file_buffer.writer, emit_facts.Facts.of(m.sema));
        defer em.deinit();
        em.poison = env.sanitize();
        em.no_proofs = env.flag("RIG_NO_PROOFS");
        em.strict_optionals = env.flag("RIG_STRICT_OPTIONALS");
        em.yield_checks = tasks;
        em.places = kind.places;
        em.code_section = preempting;
        em.runtime_import = runtime_import;
        em.file = try packageFile(allocator, graph, m);
        if (kind.units > 1) em.split_stem = m.out_basename[0 .. m.out_basename.len - ".zig".len];
        try em.emit(m.ir);
        links_libc = links_libc or em.links_libc;
        uses_symbols = uses_symbols or em.uses_symbols;
        uses_chars = uses_chars or em.uses_chars;
        // The root module's settings; a batch's root has its own.
        if (i == 0 and !kind.batch) {
            var config = env.rootConfig(hook, task_guard, makesActors(graph), reads);
            config.preempt = preempting;
            config.pgo = kind.pgo;
            config.interrupt = em.interrupt;
            // A program with error fields reads them through its glue.
            if (glue) config.error_glue = emit.errors_filename;
            try config.write(&file_buffer.writer);
        }
        // Zig addresses a file with u32 offsets (`std.zig.Ast.ByteOffset`).
        if (file_buffer.written().len > std.math.maxInt(u32)) fatal("error: cannot emit `{s}`: its Zig is 4 GiB or larger, more than Zig reads in one file; split it into modules", .{m.display});
        // The root names the program's other modules, whose sites a
        // failure's trace reads (`rig.siteTables`).
        if (i == 0) {
            try file_buffer.writer.writeAll("\npub const " ++ decl(.sites_of) ++ " = .{");
            for (graph.modules.items[1..]) |*other| try file_buffer.writer.print(" @import(\"{s}\"),", .{other.out_basename});
            try file_buffer.writer.writeAll(" };\n");
        }
        try files.append(allocator, .{ .path = m.out_basename, .contents = file_buffer.written(), .module = kind.places });
        for (m.shims.items) |shim| {
            // A shim beside the runtime imports it by its path; in a batch
            // it imports the module the batch shares.
            const contents = if (kind.batch) try std.mem.replaceOwned(u8, allocator, shim.source, "@import(\"../runtime.zig\")", "@import(\"" ++ emit.runtime_module ++ "\")") else shim.source;
            try files.append(allocator, .{ .path = try std.fs.path.join(allocator, &.{ "rig", "std", shim.name }), .contents = contents });
        }
        if (i == 0) root_source = file_buffer.written();
        if (env.mapTrace() and m.is_std and std.mem.eql(u8, m.name, "std." ++ rig.builtin_module_name)) {
            const at = files.items.len - 1 - m.shims.items.len;
            var what: []const u8 = "";
            files.items[at].contents = map_trace.instrument(allocator, files.items[at].contents, &what) catch |err| switch (err) {
                error.MapTraceDrift => fatal("internal error: RIG_MAP_TRACE cannot trace the built-in Map and Set: `{s}` is not where it expects", .{what}),
                else => |e| return e,
            };
        }
    }
    // Each file the program embeds, once, at its place (`sema.EmbedSite`):
    // the modules are at the package's top, and Zig embeds only a file
    // under it. Its bytes are part of the package, so a build with other
    // bytes is another build (`storeEntry`, `keptBuild`).
    var embedded: std.StringHashMapUnmanaged(void) = .empty;
    for (graph.modules.items) |*m| for (m.sema.embed_sites.items) |site| {
        if (site.place.len == 0 or embedded.contains(site.place)) continue;
        try embedded.put(allocator, site.place, {});
        const bytes = site.bytes orelse std.Io.Dir.cwd().readFileAlloc(graph.io, site.file, allocator, .limited(modules.max_source_bytes + 1)) catch |err| switch (err) {
            error.OutOfMemory => |e| return e,
            else => fatal("error: $embed: cannot read `{s}` ({s})", .{ site.file, modules.fileError(err) }),
        };
        try files.append(allocator, .{ .path = site.place, .contents = bytes });
    };
    // The program's error glue (`emit.writeErrorGlue`).
    if (glue) {
        const mods = try allocator.alloc(emit.GlueModule, graph.modules.items.len);
        for (graph.modules.items, mods) |*m, *g| g.* = .{ .facts = emit_facts.Facts.of(m.sema), .path = m.out_basename };
        var out: std.Io.Writer.Allocating = .init(allocator);
        try emit.writeErrorGlue(allocator, &out.writer, mods, runtime_import);
        try files.append(allocator, .{ .path = emit.errors_filename, .contents = out.written() });
    }
    // std's chars, for a slot padded by its characters, where no module
    // of std that names them brought them.
    if (uses_chars) {
        const have = for (files.items) |f| {
            if (std.mem.eql(u8, f.path, emit.chars_filename)) break true;
        } else false;
        if (!have) {
            const shims = (try graph.stdZigFiles(std.fs.path.basename(emit.chars_filename))) orelse fatal("error: the standard library has no `{s}`", .{std.fs.path.basename(emit.chars_filename)});
            for (shims) |shim| try files.append(allocator, .{ .path = try std.fs.path.join(allocator, &.{ "rig", "std", shim.name }), .contents = shim.source });
        }
    }
    // Every symbol of every module, numbered once (`src/symbols.zig`).
    if (uses_symbols) {
        const sources = try allocator.alloc(symbols.Source, graph.modules.items.len);
        for (graph.modules.items, sources) |*m, *s| s.* = .{ .source = m.source, .ir = m.ir };
        var out: std.Io.Writer.Allocating = .init(allocator);
        try symbols.write(allocator, &out.writer, try symbols.collect(allocator, sources), runtime_import);
        try files.append(allocator, .{ .path = emit.symbols_filename, .contents = out.written() });
    }
    return .{ .files = files, .root_source = root_source, .links_libc = links_libc, .units = kind.units, .preempting = preempting };
}

/// The root of each unit of a split build, `__rig_unit_K.zig`, the
/// executable's root, `__rig_entry.zig`, and the error seed every root
/// names first, `__rig_errseed.zig` (`rig.split`). Each root declares
/// what the runtime and Zig's std read from the root: the `panic`,
/// `std_options`, and `__rig_` settings of `root`, the program's root
/// or `rig test`'s driver, whose `main` unit 0 runs.
fn splitFiles(allocator: std.mem.Allocator, env: Env, graph: *modules.ModuleGraph, files: *std.ArrayList(PackageFile), root: []const u8, root_source: []const u8, n: u16) !void {
    var names: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (files.items) |f| try errorNames(allocator, &names, f.contents);
    try zigErrorNames(allocator, graph.io, env, &names);
    names.sort(struct {
        keys: []const []const u8,
        pub fn lessThan(c: @This(), a: usize, b: usize) bool {
            return std.mem.lessThan(u8, c.keys[a], c.keys[b]);
        }
    }{ .keys = names.keys() });
    var seed: std.Io.Writer.Allocating = .init(allocator);
    try seed.writer.writeAll("//! Every error name the program can make, which each unit of a split\n//! build names first, so that every unit numbers them alike.\npub const All = error{\n");
    for (names.keys()) |name| try seed.writer.print("    {f},\n", .{std.zig.fmtIdFlags(name, .{ .allow_primitive = true, .allow_underscore = true })});
    try seed.writer.writeAll("};\n");
    try files.append(allocator, .{ .path = "__rig_errseed.zig", .contents = seed.written() });

    var decls: std.Io.Writer.Allocating = .init(allocator);
    try decls.writer.print("const std = @import(\"std\");\nconst rig = @import(\"{s}\");\npub const " ++ decl(.program) ++ " = @import(\"{s}\");\n", .{ emit.runtime_filename, root });
    var lines = std.mem.splitScalar(u8, root_source, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "pub const ")) continue;
        const rest = line["pub const ".len..];
        const name = rest[0 .. std.mem.indexOfAny(u8, rest, " :") orelse continue];
        if (eql(name, "panic") or eql(name, "std_options") or std.mem.startsWith(u8, name, "__rig_"))
            try decls.writer.print("pub const {s} = " ++ decl(.program) ++ ".{s};\n", .{ name, name });
    }
    for (0..n + 1) |k| {
        var unit_root: std.Io.Writer.Allocating = .init(allocator);
        if (k < n) try unit_root.writer.print("//! Unit {d} of {d} of a split build (`rig.split`).\ncomptime {{\n    _ = @import(\"__rig_errseed.zig\").All;\n}}\n", .{ k, n }) else try unit_root.writer.print("//! The root of a split build's executable, linked with its {d} units (`rig.split`).\n", .{n});
        try unit_root.writer.writeAll(decls.written());
        try unit_root.writer.print("pub const " ++ decl(.unit) ++ " = struct {{\n    pub const id: u32 = {d};\n    pub const count: u32 = {d};\n}};\n", .{ k, n });
        if (k < n) {
            try unit_root.writer.writeAll("comptime {\n");
            for (graph.modules.items) |*m| try unit_root.writer.print("    _ = @import(\"{s}\");\n", .{m.out_basename});
            try unit_root.writer.writeAll("    " ++ rt(.split) ++ ".exportUnit(@import(\"__rig_errseed.zig\").All);\n}\n");
        } else try unit_root.writer.writeAll("pub fn main(init: std.process.Init.Minimal) u8 {\n    return " ++ rt(.split) ++ ".start(init);\n}\n");
        try files.append(allocator, .{ .path = if (k < n) try allocator.print("__rig_unit_{d}.zig", .{k}) else "__rig_entry.zig", .contents = unit_root.written() });
    }
}

/// Add each error name `source` writes, `error.Name` or in an
/// `error{A, B}`, to `names`.
fn errorNames(allocator: std.mem.Allocator, names: *std.StringArrayHashMapUnmanaged(void), source: []const u8) !void {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, source, i, "error")) |at| {
        i = at + "error".len;
        if (at > 0 and (std.ascii.isAlphanumeric(source[at - 1]) or source[at - 1] == '_' or source[at - 1] == '@')) continue;
        if (i < source.len and source[i] == '.') {
            if (identAt(source, i + 1)) |id| try names.put(allocator, id, {});
        } else if (i < source.len and source[i] == '{') {
            const end = std.mem.indexOfScalarPos(u8, source, i, '}') orelse continue;
            var j = i + 1;
            while (j < end) {
                const c = source[j];
                if (c == '/' and j + 1 < end and source[j + 1] == '/') {
                    j = std.mem.indexOfScalarPos(u8, source, j, '\n') orelse end;
                } else if (identAt(source[0..end], j)) |id| {
                    try names.put(allocator, id, {});
                    j += id.len + (if (c == '@') @as(usize, 3) else 0);
                } else j += 1;
            }
            i = end;
        }
    }
}

/// The identifier at `at`, `name` or `@"name"`, as its name.
fn identAt(source: []const u8, at: usize) ?[]const u8 {
    if (at >= source.len) return null;
    if (source[at] == '@') {
        if (at + 1 >= source.len or source[at + 1] != '"') return null;
        const end = std.mem.indexOfScalarPos(u8, source, at + 2, '"') orelse return null;
        const name = source[at + 2 .. end];
        if (name.len == 0 or std.mem.indexOfAny(u8, name, "\\\n") != null) return null;
        return name;
    }
    if (!std.ascii.isAlphabetic(source[at]) and source[at] != '_') return null;
    var end = at + 1;
    while (end < source.len and (std.ascii.isAlphanumeric(source[end]) or source[end] == '_')) end += 1;
    const name = source[at..end];
    return if (eql(name, "_")) null else name;
}

/// The error names Zig's standard library writes (`errorNames`), read
/// from the library of the Zig that builds the program.
fn zigErrorNames(allocator: std.mem.Allocator, io: std.Io, env: Env, names: *std.StringArrayHashMapUnmanaged(void)) !void {
    const r = std.process.run(allocator, io, .{ .argv = &.{ env.zig(), "env" }, .stdout_limit = .limited(1 << 16), .stderr_limit = .limited(1 << 16) }) catch |err| fatal("error: cannot run `{s} env`: {s}", .{ env.zig(), @errorName(err) });
    const key = ".std_dir = \"";
    const at = std.mem.indexOf(u8, r.stdout, key) orelse fatal("error: `{s} env` names no std_dir", .{env.zig()});
    const rest = r.stdout[at + key.len ..];
    const std_dir = rest[0 .. std.mem.indexOfScalar(u8, rest, '"') orelse fatal("error: `{s} env` names no std_dir", .{env.zig()})];
    var dir = std.Io.Dir.cwd().openDir(io, std_dir, .{ .iterate = true }) catch |err| fatal("error: cannot read Zig's std at `{s}`: {s}", .{ std_dir, @errorName(err) });
    defer dir.close(io);
    var walker = try dir.walk(allocator);
    defer walker.deinit();
    while (try walker.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.basename, ".zig")) continue;
        const source = try e.dir.readFileAlloc(io, e.basename, allocator, .limited(1 << 26));
        try errorNames(allocator, names, source);
    }
}

/// Write each file of a package into `dir`, leaving a file that already
/// holds the same contents untouched, so Zig's cache sees it unchanged.
fn writePackage(allocator: std.mem.Allocator, io: std.Io, dir: []const u8, files: []const PackageFile) !void {
    var absolute: ?[]const u8 = null;
    for (files) |f| {
        const path = try std.fs.path.join(allocator, &.{ dir, f.path });
        // An embedded file's absolute path (`emit.embed_dir_mark`), in a
        // module that holds one.
        var contents = f.contents;
        if (std.mem.endsWith(u8, f.path, ".zig") and std.mem.find(u8, contents, emit.embed_dir_mark) != null) {
            const root = absolute orelse blk: {
                const abs = if (std.fs.path.isAbsolute(dir)) dir else try std.fs.path.join(allocator, &.{ try std.process.currentPathAlloc(io, allocator), dir });
                absolute = abs;
                break :blk abs;
            };
            const here = try std.fs.path.join(allocator, &.{ root, std.fs.path.dirname(f.path) orelse "" });
            contents = try std.mem.replaceOwned(u8, allocator, contents, emit.embed_dir_mark, try allocator.print("{f}/", .{std.zig.fmtString(here)}));
        }
        // A module's sites, in a table it carries, once nothing more
        // changes its text (`emit.placeSites`, `emit.writeSiteTable`).
        if (f.module) {
            const placed = try emit.placeSites(allocator, contents);
            contents = placed.zig;
            if (placed.sites.len > 0 or placed.lines.len > 0) {
                var with: std.Io.Writer.Allocating = try .initCapacity(allocator, contents.len + placed.sites.len + placed.lines.len + 256);
                try with.writer.writeAll(contents);
                try emit.writeSiteTable(&with.writer, placed.sites, placed.lines);
                contents = with.written();
            }
        }
        try writeChanged(allocator, io, path, contents);
    }
}

/// Write `contents` to `path`, unless the file already holds them.
fn writeChanged(allocator: std.mem.Allocator, io: std.Io, path: []const u8, contents: []const u8) !void {
    if (std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(contents.len + 1))) |old| {
        if (std.mem.eql(u8, old, contents)) return;
    } else |_| {}
    try writeFile(io, path, contents);
}

/// The entry of `RIG_BUILD_STORE` for a package: a directory named by a
/// hash of the Zig command (`zig_args`) and every file's path and
/// contents, so the same package built the same way from any program or
/// checkout shares one entry. The entry is the package's Zig cache, and
/// holds the package in `package/` and the time of its last use in
/// `used`. The hash only chooses where to look: Zig still checks every
/// input of a cached build. Zig keys a cached build by the path of its
/// root module, relative to the current directory unless it lies in the
/// cache, which is why the package lives in the cache: a build from any
/// directory finds it.
fn storeEntry(allocator: std.mem.Allocator, io: std.Io, store: []const u8, zig_args: []const []const u8, files: []const PackageFile) ![]const u8 {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    const Part = struct {
        fn add(hash: *std.crypto.hash.sha2.Sha256, bytes: []const u8) void {
            var len: [8]u8 = undefined;
            std.mem.writeInt(u64, &len, bytes.len, .little);
            hash.update(&len);
            hash.update(bytes);
        }
    };
    Part.add(&h, "rig build store 1");
    for (zig_args) |arg| Part.add(&h, arg);
    for (files) |f| {
        Part.add(&h, f.path);
        Part.add(&h, f.contents);
    }
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    h.final(&digest);
    return std.fs.path.join(allocator, &.{ try storeRoot(allocator, io, store), &std.fmt.bytesToHex(digest[0..16], .lower) });
}

/// The directory `RIG_BUILD_STORE` names, resolved: the store may be a
/// link to a directory elsewhere. It is created only when it is not there.
fn storeRoot(allocator: std.mem.Allocator, io: std.Io, store: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().realPathFileAlloc(io, store, allocator) catch {
        std.Io.Dir.cwd().createDirPath(io, store) catch |err| fatal("error: cannot create RIG_BUILD_STORE `{s}`: {s}", .{ store, @errorName(err) });
        return std.Io.Dir.cwd().realPathFileAlloc(io, store, allocator) catch |err| fatal("error: cannot find RIG_BUILD_STORE `{s}`: {s}", .{ store, @errorName(err) });
    };
}

/// A hash's part, its length first, so no two lists of parts hash alike.
fn hashPart(hash: *std.crypto.hash.sha2.Sha256, bytes: []const u8) void {
    var len: [8]u8 = undefined;
    std.mem.writeInt(u64, &len, bytes.len, .little);
    hash.update(&len);
    hash.update(bytes);
}

/// The path `rel` names from a file at `from` (both relative to the
/// package, `/` between their parts), normalized; null when it leaves
/// the package or names a module (`std`, `rig`). A file any `embedded`
/// names may be of any kind; any other is a Zig file.
fn importedPath(allocator: std.mem.Allocator, from: []const u8, rel: []const u8, embedded: bool) !?[]const u8 {
    if ((!embedded and !std.mem.endsWith(u8, rel, ".zig")) or std.fs.path.isAbsolutePosix(rel)) return null;
    var parts: std.ArrayList([]const u8) = .empty;
    var dir = std.mem.tokenizeAny(u8, std.fs.path.dirnamePosix(from) orelse "", "/\\");
    while (dir.next()) |p| try parts.append(allocator, p);
    var it = std.mem.tokenizeScalar(u8, rel, '/');
    while (it.next()) |p| {
        if (std.mem.eql(u8, p, ".")) continue;
        if (std.mem.eql(u8, p, "..")) {
            if (parts.items.len == 0) return null;
            _ = parts.pop();
        } else try parts.append(allocator, p);
    }
    return try std.mem.join(allocator, "/", parts.items);
}

/// The path from a file in directory `from` to `to` (both relative to
/// the package, `/` between their parts), as an `@import` names it.
fn importPath(allocator: std.mem.Allocator, from: []const u8, to: []const u8) ![]const u8 {
    var a: std.ArrayList([]const u8) = .empty;
    var b: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, from, '/');
    while (it.next()) |part| try a.append(allocator, part);
    it = std.mem.tokenizeScalar(u8, to, '/');
    while (it.next()) |part| try b.append(allocator, part);
    var common: usize = 0;
    while (common < a.items.len and common + 1 < b.items.len and std.mem.eql(u8, a.items[common], b.items[common])) common += 1;
    var out: std.Io.Writer.Allocating = .init(allocator);
    for (common..a.items.len) |_| try out.writer.writeAll("../");
    for (b.items[common..], common..) |part, k| {
        if (k > common) try out.writer.writeAll("/");
        try out.writer.writeAll(part);
    }
    return out.written();
}

/// Place the files of program `sub` (`pN`) of a batch, its root module
/// `root` among them, in `placed`. Every file but the root goes to
/// `s/ID/PATH`, ID a hash of its path, its contents, and the IDs of the
/// files it imports, so a file is one file of the batch however many of
/// its programs have it, as long as what it imports is the same too:
/// Zig then compiles it once, where a copy in each program's directory
/// is compiled once a program (a batch whose every program uses
/// std.terminal would compile it hundreds of times). Each `@import` of
/// another file of the package names that file's place. The root stays
/// at `sub/PATH`. `seen` holds the places already in `placed`. Files
/// that import each other in a cycle, which no Rig program makes, keep
/// the package as it is, in `sub`.
fn placeBatchFiles(allocator: std.mem.Allocator, sub: []const u8, root: []const u8, files: []const PackageFile, placed: *std.ArrayList(PackageFile), seen: *std.StringHashMapUnmanaged(void)) !void {
    const Import = struct { start: usize, end: usize, target: usize };
    var index: std.StringHashMapUnmanaged(usize) = .empty;
    const paths = try allocator.alloc([]const u8, files.len);
    for (files, paths, 0..) |f, *p, i| {
        p.* = (try importedPath(allocator, "", f.path, false)) orelse f.path;
        try index.put(allocator, p.*, i);
    }
    const imports = try allocator.alloc([]const Import, files.len);
    for (files, paths, imports) |f, from, *list| {
        var found: std.ArrayList(Import) = .empty;
        // A module's `@import` of another file, and its `@embedFile` of a
        // file the program embeds (`sema.EmbedSite`), which it also names
        // for the assembler (`emit.embed_dir_mark`).
        for ([_][]const u8{ "@import(\"", "@embedFile(\"", emit.embed_dir_mark }) |open| {
            var at: usize = 0;
            while (std.mem.indexOfPos(u8, f.contents, at, open)) |s| {
                const start = s + open.len;
                const end = std.mem.indexOfScalarPos(u8, f.contents, start, '"') orelse break;
                at = end;
                const target = (try importedPath(allocator, from, f.contents[start..end], open[0] != '@' or open[1] == 'e')) orelse continue;
                if (index.get(target)) |j| try found.append(allocator, .{ .start = start, .end = end, .target = j });
            }
        }
        try stable.sort(Import, allocator, found.items, {}, struct {
            fn lessThan(_: void, x: Import, y: Import) bool {
                return x.start < y.start;
            }
        }.lessThan);
        list.* = found.items;
    }
    const Mark = enum { new, open, done };
    const Ids = struct {
        files: []const PackageFile,
        paths: []const []const u8,
        imports: []const []const Import,
        state: []Mark,
        ids: [][32]u8,
        fn visit(self: *@This(), i: usize) bool {
            switch (self.state[i]) {
                .open => return false,
                .done => return true,
                .new => {},
            }
            self.state[i] = .open;
            var h = std.crypto.hash.sha2.Sha256.init(.{});
            hashPart(&h, "rig batch file 1");
            hashPart(&h, self.paths[i]);
            hashPart(&h, self.files[i].contents);
            for (self.imports[i]) |imp| {
                if (!self.visit(imp.target)) return false;
                hashPart(&h, &self.ids[imp.target]);
            }
            var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
            h.final(&digest);
            self.ids[i] = std.fmt.bytesToHex(digest[0..16], .lower);
            self.state[i] = .done;
            return true;
        }
    };
    var ids: Ids = .{ .files = files, .paths = paths, .imports = imports, .state = try allocator.alloc(Mark, files.len), .ids = try allocator.alloc([32]u8, files.len) };
    @memset(ids.state, .new);
    var whole = true;
    for (0..files.len) |i| whole = whole and ids.visit(i);
    const places = try allocator.alloc([]const u8, files.len);
    for (files, paths, places, 0..) |f, p, *place, i| {
        place.* = if (!whole or std.mem.eql(u8, f.path, root))
            try std.fmt.allocPrint(allocator, "{s}/{s}", .{ sub, p })
        else
            try std.fmt.allocPrint(allocator, "s/{s}/{s}", .{ &ids.ids[i], p });
    }
    for (files, places, imports) |f, place, list| {
        if (seen.contains(place)) continue;
        try seen.put(allocator, place, {});
        if (!whole) {
            try placed.append(allocator, .{ .path = place, .contents = f.contents, .module = f.module });
            continue;
        }
        var out: std.Io.Writer.Allocating = .init(allocator);
        var from: usize = 0;
        for (list) |imp| {
            try out.writer.writeAll(f.contents[from..imp.start]);
            try out.writer.writeAll(try importPath(allocator, std.fs.path.dirnamePosix(place) orelse "", places[imp.target]));
            from = imp.end;
        }
        try out.writer.writeAll(f.contents[from..]);
        try placed.append(allocator, .{ .path = place, .contents = out.written(), .module = f.module });
    }
}

/// Replace `path` with `contents` atomically, so a concurrent build of the
/// same program never reads a partly written file.
fn writeFile(io: std.Io, path: []const u8, contents: []const u8) !void {
    var file = std.Io.Dir.cwd().createFileAtomic(io, path, .{ .make_path = true, .replace = true }) catch |err|
        fatal("error: cannot write `{s}`: {s}", .{ path, @errorName(err) });
    defer file.deinit(io);
    file.file.writeStreamingAll(io, contents) catch |err| fatal("error: cannot write `{s}`: {s}", .{ path, @errorName(err) });
    file.replace(io) catch |err| fatal("error: cannot write `{s}`: {s}", .{ path, @errorName(err) });
}

/// `$RIG_OUT_DIR` when set. Otherwise a directory private to
/// this user and project under the cache home. A seeded package, whose
/// files have the same names and other contents (`PackageKind.seeded`),
/// has a directory of its own, so neither build takes the other's files
/// or replaces them.
fn outputDir(allocator: std.mem.Allocator, env: Env, root: *const modules.Module, seeded: bool) ![]const u8 {
    if (env.get("RIG_OUT_DIR")) |dir| return if (seeded) std.fs.path.join(allocator, &.{ dir, "seeded" }) else dir;
    const base = (try cacheHome(allocator, env)) orelse fatal("error: set RIG_OUT_DIR, XDG_CACHE_HOME, or HOME for emitted Zig", .{});
    const project = try allocator.print("{s}{s}-{x:0>16}", .{ root.name, if (seeded) "-seeded" else "", std.hash.Wyhash.hash(0, root.path) });
    return std.fs.path.join(allocator, &.{ base, project });
}

/// Where `rig run` and `rig build` keep each program's package when
/// `$RIG_OUT_DIR` names no directory: `$XDG_CACHE_HOME/rig`, or
/// `~/.cache/rig`. A variable that is not an absolute path is ignored,
/// as the XDG Base Directory spec says, so a relative one never names a
/// directory under the current one. Null with neither usable.
fn cacheHome(allocator: std.mem.Allocator, env: Env) !?[]const u8 {
    if (env.get("XDG_CACHE_HOME")) |x| if (std.fs.path.isAbsolute(x)) return try std.fs.path.join(allocator, &.{ x, "rig" });
    if (env.get("HOME")) |home| if (std.fs.path.isAbsolute(home)) return try std.fs.path.join(allocator, &.{ home, ".cache", "rig" });
    return null;
}

/// How long a package directory in the cache home is kept unused, and
/// how often the cache home is trimmed of older ones.
const cache_keep_days = 5;
const cache_trim_days = 1;

/// The most the cache home holds, in gigabytes, unless `RIG_CACHE_MAX_GB`
/// says another (0 for no limit), and how soon a cache over it is
/// trimmed again.
const cache_default_max_gb = 10;
const cache_over_trim_minutes = 10;

/// The tag rig writes in a cache home it makes (https://bford.info/cachedir/),
/// which also tells backup tools to skip it. The trim and `rig clean`
/// act only on a home that holds it.
const cache_tag_name = "CACHEDIR.TAG";
const cache_tag_signature = "Signature: 8a477f597d28d172789f06886806bc55";
const cache_tag = cache_tag_signature ++ "\n# This file is a cache directory tag created by rig.\n# For information about cache directory tags, see https://bford.info/cachedir/\n";

/// The lock file in each package, which a run, build, or test holds a
/// shared lock on while it uses the package (`holdPackage`), and the
/// trim and `rig clean` an exclusive one while they remove it. The
/// system releases a lock when its process ends, however it ends.
const package_lock = ".lock";

/// The file in each package holding its size in bytes (the files under
/// it but this one), as the build that last ran there measured it
/// (`recordSize`), and the file in the cache home holding the estimate of
/// every package's size added up. The estimate is what a run reads to
/// learn whether the cache is over its limit; a trim measures it anew.
const package_size = ".size";
const cache_usage = ".usage";

/// What rig itself makes in the cache home, the only entries the trim
/// and `rig clean` remove. Anything else there is left alone.
const CacheEntry = enum {
    /// A program's package (`outputDir`): a directory named
    /// `<name>-<16 lowercase hex digits>` whose `rig` directory holds
    /// the runtime rig writes, none of them a link.
    package,
    /// A package being removed: a directory `.trash-<16 hex digits>`.
    trash,
    /// The empty file `.trimmed`, whose time is the last trim's.
    stamp,
    /// `CACHEDIR.TAG`, as rig writes it.
    tag,
    /// The file `.usage`, the estimate of the cache's size.
    usage,

    /// The kind of the entry `name` of `dir`, or null for anything rig
    /// did not make, a symbolic link included.
    fn of(dir: std.Io.Dir, io: std.Io, name: []const u8, kind: std.Io.File.Kind) ?CacheEntry {
        if (kind == .file and eql(name, ".trimmed")) {
            const st = dir.statFile(io, name, .{ .follow_symlinks = false }) catch return null;
            return if (st.kind == .file and st.size == 0) .stamp else null;
        }
        if (kind == .file and eql(name, cache_usage)) {
            const st = dir.statFile(io, name, .{ .follow_symlinks = false }) catch return null;
            return if (st.kind == .file and st.size <= 32) .usage else null;
        }
        if (kind == .file and eql(name, cache_tag_name)) return if (isTag(dir, io)) .tag else null;
        if (kind != .directory) return null;
        if (std.mem.startsWith(u8, name, ".trash-") and hexTail(name, ".trash-".len)) return .trash;
        if (name.len <= 17 or name[name.len - 17] != '-' or !hexTail(name, name.len - 16)) return null;
        var pd = dir.openDir(io, name, .{ .follow_symlinks = false }) catch return null;
        defer pd.close(io);
        const r = pd.statFile(io, "rig", .{ .follow_symlinks = false }) catch return null;
        if (r.kind != .directory) return null;
        const st = pd.statFile(io, emit.runtime_filename, .{ .follow_symlinks = false }) catch return null;
        return if (st.kind == .file) .package else null;
    }

    /// Whether `name` from `start` on is exactly 16 lowercase hex
    /// digits, as rig writes them.
    fn hexTail(name: []const u8, start: usize) bool {
        if (name.len != start + 16) return false;
        for (name[start..]) |c| if (!std.ascii.isDigit(c) and (c < 'a' or c > 'f')) return false;
        return true;
    }
};

/// Whether `dir` holds rig's `CACHEDIR.TAG`, a regular file that starts
/// with the tag's signature.
fn isTag(dir: std.Io.Dir, io: std.Io) bool {
    const st = dir.statFile(io, cache_tag_name, .{ .follow_symlinks = false }) catch return false;
    if (st.kind != .file) return false;
    var buffer: [cache_tag_signature.len]u8 = undefined;
    const f = dir.openFile(io, cache_tag_name, .{ .follow_symlinks = false }) catch return false;
    defer f.close(io);
    const n = f.readPositionalAll(io, &buffer, 0) catch return false;
    return n == buffer.len and std.mem.eql(u8, &buffer, cache_tag_signature);
}

/// The cache home `home`, opened, when it is rig's: a directory, not a
/// link, that holds rig's tag. Null otherwise, with why in `why`.
fn openCacheHome(io: std.Io, home: []const u8, why: *[]const u8) ?std.Io.Dir {
    const cwd = std.Io.Dir.cwd();
    const st = cwd.statFile(io, home, .{ .follow_symlinks = false }) catch {
        why.* = "missing";
        return null;
    };
    if (st.kind == .sym_link) {
        why.* = "it is a symbolic link, and rig removes files only in a cache directory it made";
        return null;
    }
    var d = cwd.openDir(io, home, .{ .iterate = true, .follow_symlinks = false }) catch {
        why.* = "it cannot be opened";
        return null;
    };
    if (!isTag(d, io)) {
        d.close(io);
        why.* = "it holds no " ++ cache_tag_name ++ " from rig, so rig did not make it";
        return null;
    }
    return d;
}

/// Write rig's tag in the cache home `home` when rig makes it, or when
/// it holds rig's packages or stamp and nothing else (a home an earlier
/// rig made before it wrote tags). A home with anything else in it, or that is a
/// link, stays untagged, so the trim and `rig clean` leave it alone.
fn tagCacheHome(io: std.Io, home: []const u8) void {
    const cwd = std.Io.Dir.cwd();
    const st = cwd.statFile(io, home, .{ .follow_symlinks = false }) catch {
        cwd.createDirPath(io, home) catch return;
        writeTag(io, home);
        return;
    };
    if (st.kind != .directory) return;
    var d = cwd.openDir(io, home, .{ .iterate = true, .follow_symlinks = false }) catch return;
    defer d.close(io);
    if (d.statFile(io, cache_tag_name, .{ .follow_symlinks = false })) |_| return else |_| {}
    // Proof that rig made it: at least one package or rig's stamp, and
    // nothing else. Trash, known by its name alone, and an empty
    // directory prove nothing.
    var proof = false;
    var it = d.iterate();
    while (it.next(io) catch return) |entry| switch (CacheEntry.of(d, io, entry.name, entry.kind) orelse return) {
        .package, .stamp, .usage => proof = true,
        .trash, .tag => return,
    };
    if (proof) writeTag(io, home);
}

fn writeTag(io: std.Io, home: []const u8) void {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&buffer, "{s}/{s}", .{ home, cache_tag_name }) catch return;
    var file = std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = false }) catch return;
    defer file.deinit(io);
    file.file.writeStreamingAll(io, cache_tag) catch return;
    file.link(io) catch {};
}

/// Make the package directory `dir` and hold a shared lock on its lock
/// file until this process ends, so no trim or `rig clean` removes it
/// while it is written or its program runs; then mark it used. A lock
/// taken on a package a trim renamed away meanwhile is let go, and the
/// package made again. Where the system has no file locks, the package
/// is used unlocked (and no trim runs: `lockForRemoval`).
fn holdPackage(allocator: std.mem.Allocator, io: std.Io, dir: []const u8) void {
    const cwd = std.Io.Dir.cwd();
    const path = std.fs.path.join(allocator, &.{ dir, package_lock }) catch return;
    for (0..8) |_| {
        cwd.createDirPath(io, dir) catch continue;
        const f = openLock(io, cwd, path) orelse continue;
        f.lock(io, .shared) catch {
            f.close(io);
            break;
        };
        const held = f.stat(io) catch break;
        const now = cwd.statFile(io, path, .{ .follow_symlinks = false }) catch {
            f.close(io);
            continue;
        };
        if (now.inode == held.inode) break;
        f.close(io);
    }
    cwd.setTimestampsNow(io, dir, .{}) catch {};
}

/// The lock file at `path` of `dir`, opened to read and write (Linux NFS
/// takes a lock only in the mode a file is open for), made if missing,
/// and never through a link. Null if it cannot be opened.
fn openLock(io: std.Io, dir: std.Io.Dir, path: []const u8) ?std.Io.File {
    for (0..2) |_| {
        if (dir.openFile(io, path, .{ .mode = .read_write, .follow_symlinks = false })) |f| return f else |err| if (err != error.FileNotFound) return null;
        if (dir.createFile(io, path, .{ .read = true, .exclusive = true })) |f| return f else |err| if (err != error.PathAlreadyExists) return null;
    }
    return null;
}

/// The lock file of the package `name` of `dir`, locked exclusively, or
/// null when a run, build, or test holds it (or it is no regular file).
/// `error.FileLocksUnsupported` where the system has no file locks: no
/// trim or clean can know a package is unused there.
/// `created` says whether it made the lock file, which a package an
/// earlier rig made lacks, and so changed the package's time.
fn lockForRemoval(io: std.Io, dir: std.Io.Dir, name: []const u8, created: *bool) error{FileLocksUnsupported}!?std.Io.File {
    var pd = dir.openDir(io, name, .{ .follow_symlinks = false }) catch return null;
    defer pd.close(io);
    created.* = false;
    if (pd.createFile(io, package_lock, .{ .read = true, .exclusive = true })) |f| {
        f.close(io);
        created.* = true;
    } else |_| {}
    const f = openLock(io, pd, package_lock) orelse return null;
    const locked = f.tryLock(io, .exclusive) catch |err| {
        f.close(io);
        return if (err == error.FileLocksUnsupported) error.FileLocksUnsupported else null;
    };
    // Still the package at `name`, not one a run made there after
    // another trim renamed this one away.
    const held = f.stat(io) catch null;
    var lock_path: [std.fs.max_path_bytes]u8 = undefined;
    const at = std.fmt.bufPrint(&lock_path, "{s}/{s}", .{ name, package_lock }) catch null;
    const now = if (at) |path| dir.statFile(io, path, .{ .follow_symlinks = false }) catch null else null;
    if (!locked or held == null or now == null or held.?.inode != now.?.inode) {
        f.close(io);
        return null;
    }
    return f;
}

/// The time the package `name` of `dir` was last used: its own time,
/// which a run sets (`holdPackage`).
fn lastUsed(dir: std.Io.Dir, io: std.Io, name: []const u8) ?std.Io.Timestamp {
    const st = dir.statFile(io, name, .{ .follow_symlinks = false }) catch return null;
    return st.mtime;
}

/// Whether a package last used at `used` is unused by the clock read
/// now: older than `cache_keep_days`. A time in the future is fresh.
fn unusedSince(io: std.Io, used: ?std.Io.Timestamp) bool {
    const t = used orelse return false;
    return t.durationTo(std.Io.Timestamp.now(io, .real)).nanoseconds >= cache_keep_days * std.time.ns_per_day;
}

/// What became of an entry the trim or `rig clean` set out to remove.
const Removal = enum { removed, gone, busy, kept, unsupported };

/// What a package must still be, read again under its lock, to be
/// removed: anything (`rig clean`), unused for `cache_keep_days`, or
/// last used at the time the trim saw (not used since).
const Check = union(enum) { none, aged, unchanged: ?std.Io.Timestamp };

/// Remove `name` of `dir`. A package is locked exclusively first (a
/// package in use is `busy`), checked again, with `aged`, to be unused
/// by its time read under the lock (or, where taking the lock made its
/// lock file, the time before) as `check` says, and renamed out of the way in one step
/// under the lock, so a run never meets one half removed; then deleted.
/// `gone` when another process removed it first.
fn removeEntry(allocator: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, name: []const u8, kind: CacheEntry, check: Check) Removal {
    switch (kind) {
        .stamp, .tag, .usage => {
            dir.deleteFile(io, name) catch |err| return if (err == error.FileNotFound) .gone else .kept;
            return .removed;
        },
        .trash => {
            dir.deleteTree(io, name) catch return .kept;
            return .removed;
        },
        .package => {
            const before = lastUsed(dir, io, name);
            var created = false;
            const lock = (lockForRemoval(io, dir, name, &created) catch return .unsupported) orelse
                return if (dir.statFile(io, name, .{ .follow_symlinks = false })) |_| .busy else |_| .gone;
            const seen = if (created) before else lastUsed(dir, io, name);
            const fits = switch (check) {
                .none => true,
                .aged => unusedSince(io, seen),
                .unchanged => |t| t != null and seen != null and t.?.nanoseconds == seen.?.nanoseconds,
            };
            if (!fits) {
                lock.close(io);
                return .kept;
            }
            var tag: [8]u8 = undefined;
            io.random(&tag);
            const gone = allocator.print(".trash-{x}", .{&tag}) catch {
                lock.close(io);
                return .kept;
            };
            dir.rename(name, dir, gone, io) catch |err| {
                lock.close(io);
                return if (err == error.FileNotFound) .gone else .kept;
            };
            lock.close(io);
            dir.deleteTree(io, gone) catch {};
            return .removed;
        },
    }
}

/// The limit on the cache home's size in bytes: `RIG_CACHE_MAX_GB`
/// gigabytes (a decimal number), `cache_default_max_gb` when it is unset
/// or not one. Zero is no limit.
fn cacheCap(env: Env) u64 {
    const gib: f64 = 1024 * 1024 * 1024;
    const gb: f64 = if (env.get("RIG_CACHE_MAX_GB")) |text| std.fmt.parseFloat(f64, text) catch cache_default_max_gb else cache_default_max_gb;
    if (!(gb >= 0) or gb > 1e9) return cache_default_max_gb * @as(u64, gib);
    return @intFromFloat(gb * gib);
}

/// The sum of the sizes of the regular files under `dir`, links not
/// followed, apart from a `.size` directly in it.
fn treeSize(io: std.Io, dir: std.Io.Dir, top: bool, depth: u32) u64 {
    if (depth > 64) return 0;
    var total: u64 = 0;
    var it = dir.iterate();
    while (it.next(io) catch return total) |entry| switch (entry.kind) {
        .file => {
            if (top and eql(entry.name, package_size)) continue;
            const st = dir.statFile(io, entry.name, .{ .follow_symlinks = false }) catch continue;
            if (st.kind == .file) total +|= st.size;
        },
        .directory => {
            var sub = dir.openDir(io, entry.name, .{ .iterate = true, .follow_symlinks = false }) catch continue;
            defer sub.close(io);
            total +|= treeSize(io, sub, false, depth + 1);
        },
        else => {},
    };
    return total;
}

/// The size of the package `name` of `dir`, measured.
fn measurePackage(io: std.Io, dir: std.Io.Dir, name: []const u8) u64 {
    var pd = dir.openDir(io, name, .{ .iterate = true, .follow_symlinks = false }) catch return 0;
    defer pd.close(io);
    return treeSize(io, pd, true, 0);
}

/// The largest size rig believes in, a petabyte; a recorded size above it
/// is corrupt.
const size_bound: u64 = 1 << 50;

/// The number in the small file `path` of `dir`, as rig writes it: decimal
/// digits and a newline, at most `size_bound`. Null if the file is
/// missing, a link, or holds anything else (as when it is being replaced).
fn readNumber(io: std.Io, dir: std.Io.Dir, path: []const u8) ?u64 {
    const f = dir.openFile(io, path, .{ .follow_symlinks = false }) catch return null;
    defer f.close(io);
    var buffer: [32]u8 = undefined;
    const n = f.readPositionalAll(io, &buffer, 0) catch return null;
    var text = buffer[0..n];
    if (text.len < 2 or text[text.len - 1] != '\n') return null;
    text = text[0 .. text.len - 1];
    for (text) |c| if (!std.ascii.isDigit(c)) return null;
    const value = std.fmt.parseInt(u64, text, 10) catch return null;
    return if (value > size_bound) null else value;
}

/// Whether the home's `.usage` is absent or rig's own, so rig may write
/// it; a file or link rig did not make is never replaced.
fn usageWritable(io: std.Io, dir: std.Io.Dir) bool {
    const st = dir.statFile(io, cache_usage, .{ .follow_symlinks = false }) catch |err| return err == error.FileNotFound;
    return st.kind == .file and readNumber(io, dir, cache_usage) != null;
}

fn writeNumber(io: std.Io, path: []const u8, value: u64) void {
    var buffer: [32]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}\n", .{value}) catch return;
    var file = std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true }) catch return;
    defer file.deinit(io);
    file.file.writeStreamingAll(io, text) catch return;
    file.replace(io) catch {};
}

/// Record the size of the package `dir` of the cache home `home` in its
/// `.size`, and move the home's `.usage` estimate by the change. Without
/// a `.usage` (no trim has measured the cache yet) only the package's
/// size is recorded. It walks one package, never the cache.
fn recordSize(allocator: std.mem.Allocator, io: std.Io, home: []const u8, dir: []const u8) void {
    const cwd = std.Io.Dir.cwd();
    {
        // Only in a home rig made.
        var hd = cwd.openDir(io, home, .{ .follow_symlinks = false }) catch return;
        defer hd.close(io);
        if (!isTag(hd, io)) return;
    }
    var pd = cwd.openDir(io, dir, .{ .iterate = true, .follow_symlinks = false }) catch return;
    defer pd.close(io);
    const size = treeSize(io, pd, true, 0);
    const old = readNumber(io, pd, package_size);
    if (old != null and old.? == size) return;
    const size_path = std.fs.path.join(allocator, &.{ dir, package_size }) catch return;
    writeNumber(io, size_path, size);
    const usage_path = std.fs.path.join(allocator, &.{ home, cache_usage }) catch return;
    const estimate = readNumber(io, cwd, usage_path) orelse return;
    writeNumber(io, usage_path, (estimate -| (old orelse 0)) +| size);
}

/// Remove the packages in the cache home `home` that no run or build has
/// used for `cache_keep_days`, all but `current` and any a run, build,
/// or test holds (`holdPackage`), and what an interrupted trim left.
/// Then, if the packages left are over `cap` bytes (0 for no limit), it
/// removes the least recently used ones, by the time a run last set on
/// them, until the rest fit. It acts only on a home rig made
/// (`openCacheHome`). A stamp, `.trimmed`, records the last trim, so
/// this reads the directory at most once in `cache_trim_days`, or once in
/// `cache_over_trim_minutes` while the estimate in `.usage` (or its
/// absence) says the cache is over `cap`; a stamp dated in the future
/// counts as old. Each package's time is checked again, under its lock,
/// just before it goes. A trim measures every package it keeps and
/// writes the total as the new estimate. One line on stderr says how many
/// went, and why. Where the system has no file locks, nothing is
/// removed. A failure never fails the build.
fn trimCache(allocator: std.mem.Allocator, io: std.Io, home: []const u8, current: []const u8, cap: u64) void {
    var why: []const u8 = "";
    var d = openCacheHome(io, home, &why) orelse return;
    defer d.close(io);
    const now = std.Io.Timestamp.now(io, .real);
    const estimate = if (cap > 0) readNumber(io, d, cache_usage) else null;
    // A `.usage` that is not rig's is neither read nor replaced: the cache
    // is then measured at the daily pace.
    const writable = usageWritable(io, d);
    const over = cap > 0 and writable and (estimate == null or estimate.? > cap);
    const wait: i96 = if (over) cache_over_trim_minutes * std.time.ns_per_min else cache_trim_days * std.time.ns_per_day;
    if (d.statFile(io, ".trimmed", .{ .follow_symlinks = false })) |st| {
        if (st.kind != .file or st.size != 0) return;
        const age = st.mtime.durationTo(now).nanoseconds;
        if (age >= 0 and age < wait) return;
        d.setTimestampsNow(io, ".trimmed", .{ .follow_symlinks = false }) catch return;
    } else |_| {
        const file = d.createFile(io, ".trimmed", .{ .exclusive = true }) catch return;
        file.close(io);
    }
    const Item = struct { name: []const u8, kind: CacheEntry, used: ?std.Io.Timestamp = null, size: u64 = 0 };
    var old: std.ArrayList(Item) = .empty;
    var live: std.ArrayList(Item) = .empty;
    var total: u64 = 0;
    var it = d.iterate();
    while (it.next(io) catch return) |entry| {
        const kind = CacheEntry.of(d, io, entry.name, entry.kind) orelse continue;
        if (kind == .stamp or kind == .tag or kind == .usage) continue;
        var item: Item = .{ .name = allocator.dupe(u8, entry.name) catch return, .kind = kind };
        if (kind == .package) {
            item.used = lastUsed(d, io, entry.name);
            if (cap > 0) {
                const recorded = readNumber(io, d, std.fmt.allocPrint(allocator, "{s}/{s}", .{ entry.name, package_size }) catch return);
                // The package in use is measured when its build ends
                // (`recordSize`), which adds its whole size if it has
                // none recorded.
                item.size = recorded orelse if (eql(entry.name, current)) 0 else measurePackage(io, d, entry.name);
                total +|= item.size;
            }
            if (eql(entry.name, current) or !unusedSince(io, item.used)) {
                live.append(allocator, item) catch return;
                continue;
            }
        }
        old.append(allocator, item) catch return;
    }
    var aged: usize = 0;
    for (old.items) |e| switch (removeEntry(allocator, io, d, e.name, e.kind, .aged)) {
        .removed, .gone => if (e.kind == .package) {
            aged += 1;
            total -|= e.size;
        },
        .unsupported => break,
        else => {},
    };
    if (aged > 0) std.debug.print("rig: removed {d} package{s} unused for {d} days from {s}\n", .{ aged, if (aged == 1) "" else "s", cache_keep_days, home });
    var capped: usize = 0;
    if (cap > 0 and total > cap) {
        stable.sort(Item, allocator, live.items, {}, struct {
            fn before(_: void, a: Item, b: Item) bool {
                const x = if (a.used) |t| t.nanoseconds else std.math.maxInt(i96);
                const y = if (b.used) |t| t.nanoseconds else std.math.maxInt(i96);
                return x < y;
            }
        }.before) catch return;
        for (live.items) |e| {
            if (total <= cap) break;
            if (eql(e.name, current)) continue;
            switch (removeEntry(allocator, io, d, e.name, .package, .{ .unchanged = e.used })) {
                .removed, .gone => {
                    capped += 1;
                    total -|= e.size;
                },
                .unsupported => break,
                else => {},
            }
        }
    }
    if (capped > 0) std.debug.print("rig: removed {d} least recently used package{s} to keep {s} under {d:.2} GB (RIG_CACHE_MAX_GB)\n", .{ capped, if (capped == 1) "" else "s", home, @as(f64, @floatFromInt(cap)) / (1024 * 1024 * 1024) });
    if (cap > 0 and writable) {
        const path = std.fs.path.join(allocator, &.{ home, cache_usage }) catch return;
        writeNumber(io, path, total);
    }
}

/// `rig clean`: remove what rig made in its cache home, every program's
/// package and Zig cache, but a package a run, build, or test holds;
/// then the home itself, with its tag, if nothing else is in it. A home
/// rig did not make (no tag, or a link) is left alone. `$RIG_OUT_DIR`
/// and `$RIG_BUILD_STORE` are their callers'.
fn clean(allocator: std.mem.Allocator, io: std.Io, env: Env) void {
    const home = (cacheHome(allocator, env) catch fatal("error: out of memory", .{})) orelse fatal("error: set XDG_CACHE_HOME or HOME to an absolute path to name the cache", .{});
    var why: []const u8 = "";
    var d = openCacheHome(io, home, &why) orelse {
        if (eql(why, "missing")) {
            printOut(io, "rig: nothing to clean in {s}\n", .{home});
            return;
        }
        fatal("error: rig: not cleaning {s}: {s}", .{ home, why });
    };
    var found: std.ArrayList(struct { name: []const u8, kind: CacheEntry }) = .empty;
    var others = false;
    var it = d.iterate();
    while (it.next(io) catch |err| fatal("error: cannot read `{s}`: {s}", .{ home, @errorName(err) })) |entry| {
        const kind = CacheEntry.of(d, io, entry.name, entry.kind) orelse {
            others = true;
            continue;
        };
        if (kind == .stamp or kind == .tag or kind == .usage) continue;
        found.append(allocator, .{ .name = allocator.dupe(u8, entry.name) catch fatal("error: out of memory", .{}), .kind = kind }) catch fatal("error: out of memory", .{});
    }
    var removed: usize = 0;
    var busy: usize = 0;
    var kept = false;
    for (found.items) |e| switch (removeEntry(allocator, io, d, e.name, e.kind, .none)) {
        .removed, .gone => removed += @intFromBool(e.kind == .package),
        .busy => busy += 1,
        .kept => kept = true,
        .unsupported => fatal("error: rig: not cleaning {s}: this system has no file locks, so rig cannot tell which packages are in use", .{home}),
    };
    printOut(io, "rig: removed {d} package{s} from {s}\n", .{ removed, if (removed == 1) "" else "s", home });
    if (busy > 0) printOut(io, "rig: kept {d} package{s} a run, build, or test is using\n", .{ busy, if (busy == 1) "" else "s" });
    if (kept) printOut(io, "rig: kept some of rig's files in {s}, which could not be removed\n", .{home});
    if (others) printOut(io, "rig: kept {s}, which holds files rig did not make\n", .{home});
    if (others or busy > 0 or kept) {
        d.close(io);
        return;
    }
    _ = removeEntry(allocator, io, d, ".trimmed", .stamp, .none);
    _ = removeEntry(allocator, io, d, cache_usage, .usage, .none);
    _ = removeEntry(allocator, io, d, cache_tag_name, .tag, .none);
    d.close(io);
    std.Io.Dir.cwd().deleteDir(io, home) catch {};
}

// The unit tests of every compiler file, and of the runtime.
test {
    _ = rig;
    _ = diag;
    _ = fixits;
    _ = modules;
    _ = emit;
    _ = emit_facts;
    _ = sema;
    _ = proofs;
    _ = lsp;
    _ = frames;
    _ = pgo;
    _ = bolt;
    _ = macho_seal;
    _ = @import("inlining.zig");
    _ = stable;
    _ = map_trace;
    _ = @import("ownership.zig");
    _ = @import("lir.zig");
    _ = @import("runtime.zig");
    _ = @import("nametable.zig");
    _ = @import("symbols.zig");
    _ = @import("names.zig");
    _ = @import("arith.zig");
}

test "the Zig spelling of a renamed Rig name reads back as the name" {
    const names = @import("names.zig");
    var buf: [16]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try rig.writeZigIdent(&w, "rig", .rig);
    try std.testing.expectEqualStrings("@\"rig" ++ names.renamed_mark ++ "\"", w.buffered());
    try std.testing.expectEqualStrings("rig", names.rigName(w.buffered()[2 .. w.buffered().len - 1]));
}

test "the code span of a Mach-O executable runs from its first section of code to the end of its last" {
    const macho = std.macho;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const Image = extern struct { header: macho.mach_header_64, seg: macho.segment_command_64, text: macho.section_64, apart: macho.section_64 };
    const base: u64 = 0x1_0000_0000;
    const section = struct {
        fn of(name: []const u8, addr: u64, flags: u32) macho.section_64 {
            var s = std.mem.zeroes(macho.section_64);
            @memcpy(s.sectname[0..name.len], name);
            @memcpy(s.segname[0..6], "__TEXT");
            s.addr = addr;
            s.size = 0x1000;
            s.flags = flags;
            return s;
        }
    }.of;
    var image = std.mem.zeroes(Image);
    image.header.magic = macho.MH_MAGIC_64;
    image.header.ncmds = 1;
    image.header.sizeofcmds = @sizeOf(Image) - @sizeOf(macho.mach_header_64);
    image.seg.cmd = .SEGMENT_64;
    image.seg.cmdsize = image.header.sizeofcmds;
    @memcpy(image.seg.segname[0..6], "__TEXT");
    image.seg.nsects = 2;
    image.text = section("__text", base, macho.S_ATTR_PURE_INSTRUCTIONS | macho.S_ATTR_SOME_INSTRUCTIONS);
    image.apart = section("__rig_text", base + (130 << 20), macho.S_REGULAR);
    try tmp.dir.writeFile(io, .{ .sub_path = "far", .data = std.mem.asBytes(&image) });
    image.apart = section("__cstring", base + (130 << 20), macho.S_CSTRING_LITERALS);
    try tmp.dir.writeFile(io, .{ .sub_path = "plain", .data = std.mem.asBytes(&image) });
    const far = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}/far", .{tmp.sub_path});
    defer std.testing.allocator.free(far);
    const plain = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}/plain", .{tmp.sub_path});
    defer std.testing.allocator.free(plain);
    try std.testing.expectEqual(@as(?u64, (130 << 20) + 0x1000), codeSpan(std.testing.allocator, io, far));
    try std.testing.expect(codeSpan(std.testing.allocator, io, far).? > call_reach);
    try std.testing.expectEqual(@as(?u64, null), codeSpan(std.testing.allocator, io, plain));
}
