//! Module graph: loads a program and the modules it `use`s, and runs
//! every checker on each.
//!
//!   use foo          # foo.rig, or the directory foo/, in the root's directory
//!   use foo as f     # the same module, named `f` here
//!   use foo.bar      # the directory foo/bar/, named `bar` here
//!   use std.os       # the standard library's `os`, named `os` here
//!   foo.bar(...)     # qualified access to foo's `pub` declarations
//!
//! A program lives in one directory, the root file's, and a module path
//! names a file or directory from there, whichever module says it:
//! `use foo` names `foo.rig` or the directory `foo/` (not both), and
//! `use a.b.c` the directory `a/b/c/`. Every `.rig` file in a directory
//! belongs to that directory's module, so a module beneath another is a
//! directory too. Each name of a path is spelled as on disk (not through
//! a symlink under another name, nor in another case on a
//! case-insensitive filesystem). `use std.PATH` names the standard
//! library's module by the same rule, from its files embedded in the
//! compiler (`std/` in the repository), or from `$RIG_STD` when that is
//! set. A module is keyed by its qualified name (`foo`, `a.b.c`,
//! `std.os`), so a name denotes one module, and each module emits to its
//! own file in one output directory: `<name>.zig`, or
//! `__rig_std_<name>.zig` for the standard library's. The root emits to
//! `root_zig`, a name no module can have.
//!
//! A directory module is the one-file module whose source is its files
//! joined in the byte order of their names (docs/internals/INTERNALS.md,
//! "Directory modules"): each file closes its own blocks and brackets, a
//! diagnostic names the file it is in, and a `use` binds its name in its
//! own file only. Its files whose names end in `_test.rig` belong to it
//! only when it is the root of a build for `rig test`: the root may be a
//! directory, and no imported module has its test files.
//!
//! A module is checked after its imports, so modules may not import
//! each other in a cycle. A cycle or a module that cannot be read is
//! reported at the `use`. A module whose import has errors is not
//! checked (its errors would only be consequences); the import's own
//! errors are reported.

const std = @import("std");
const stable = @import("stable.zig");
const native_endian = @import("builtin").cpu.arch.endian();
const parser = @import("parser.zig");
const rig = @import("rig.zig");
const sema = @import("sema.zig");
const proofs = @import("proofs.zig");
const ownership = @import("ownership.zig");
const diag = @import("diag.zig");
const timing = @import("timing.zig");
const program = @import("program.zig");
const inlining = @import("inlining.zig");
const returns = @import("returns.zig");
const ir = parser.ir;
const std_lib = @import("rig_std");

/// The most bytes one source file or one module holds: one less than
/// 2 GiB. A position in a source is a u32 (`parser.Span`): the lower
/// half of their range addresses the source, and fits the language
/// server's line and character numbers (the protocol's `uinteger`); the
/// upper half numbers the leaves the parser wrapper adds past the
/// source's end (`rig.Parser.hiddenPos`), below sema's sentinel
/// positions (`sema.imported_decl_pos`). An emitted module is a Zig
/// file, which Zig addresses with u32 offsets too (`emitPackage`).
pub const max_source_bytes = std.math.maxInt(Position) >> 1;
const Position = @FieldType(parser.Span, "start");
/// The size in the messages of a source too large.
const max_source_text = "2 GiB";

comptime {
    for (.{ @FieldType(parser.Src, "pos"), @FieldType(parser.Token, "pos"), @FieldType(diag.Part, "start") }) |T| std.debug.assert(T == Position);
    std.debug.assert(max_source_bytes + 1 == 2 << 30);
    std.debug.assert(max_source_bytes < rig.last_hidden_pos and rig.last_hidden_pos < sema.imported_decl_pos);
}

/// The root module's emitted file. Names starting with `__rig` are the
/// emitter's, and `use` rejects them.
pub const root_zig = "__rig_main.zig";
const reserved_prefix = "__rig";

pub const ModuleId = u32;

pub const Import = struct {
    local_name: []const u8,
    target: ModuleId,
    /// The file of a directory module whose `use` binds it
    /// (`Module.parts`); 0 for a module of one file.
    file: u32 = 0,
};

pub const Shim = struct { name: []const u8, source: []const u8 };

pub const Module = struct {
    /// 1-based; also the module's identity for cross-module nominal sema.
    id: ModuleId,
    /// Real absolute path (see `realPath`): the graph's dedup key.
    path: []const u8,
    /// The path as written by the user (or derived from the root's),
    /// used in diagnostics.
    display: []const u8,
    /// The qualified name other modules `use`: the basename without
    /// `.rig`, or `std.NAME` for the standard library's.
    name: []const u8,
    /// Emitted file name: `<name>.zig`, `__rig_std_<name>.zig`, or
    /// `root_zig`.
    out_basename: []const u8,
    /// A module of the standard library.
    is_std: bool = false,
    /// The Zig files its `extern zig` blocks name (standard library
    /// modules only), which the package holds as `rig/std/<name>`.
    shims: std.ArrayList(Shim) = .empty,
    source: []const u8,
    /// A directory module: where each of its files starts in `source`,
    /// and its path. Empty for a module of one file.
    parts: []const diag.Part = &.{},
    parser: *parser.Parser,
    /// Semantic IR; `.nil` if parsing failed.
    ir: parser.Sexp = .nil,
    /// Always valid, so diagnostics (including parse and import errors)
    /// can be recorded against the module's source.
    sema: *sema.SemContext,
    imports: std.ArrayList(Import) = .empty,
    state: State = .loading,
    /// Whether the ownership checker ran on the module, and the range of
    /// `sema.diagnostics` it appended (read by test tools).
    own_ran: bool = false,
    own_diags: [2]u32 = .{ 0, 0 },

    /// `fixed`: sema checked the module, and its only errors are exact
    /// fixes it resolved (and lints), or it has none but an import is
    /// `fixed`. Its declarations and types are as sound as a checked
    /// module's, so its importers are checked too, and one
    /// `rig check --fixes=json` finds the fixes of the whole import
    /// graph; but proofs did not run on it, nor ownership, unless its
    /// only errors are stated bounds a body's copies asked for
    /// (`SemContext.onlyCopyBoundErrors`), so nothing lowers or emits it
    /// (`ModuleGraph.hasErrors`).
    pub const State = enum { loading, checked, fixed, failed };
};

pub const ModuleGraph = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    arena: std.heap.ArenaAllocator,
    /// Modules in load order; the root is first.
    modules: std.ArrayList(Module) = .empty,
    by_path: std.StringHashMapUnmanaged(ModuleId) = .empty,
    by_name: std.StringHashMapUnmanaged(ModuleId) = .empty,
    /// `$RIG_STD`: the standard library's directory, in place of the
    /// copy embedded in the compiler.
    std_dir: ?[]const u8 = null,
    /// Every module's context by id, which each context shares. Allocated
    /// with the first module, so it stays put when the graph is moved.
    semas: ?*sema.ModuleMap = null,
    /// Errors with no source position (the root file cannot be read).
    errors: std.ArrayList([]const u8) = .empty,
    /// Where `rig check --time` adds the time of each pass.
    timing: ?*timing.Timing = null,
    /// The program is built for `rig test`: the root, when it is a
    /// directory module, has its `_test.rig` files. An imported module
    /// never does.
    with_tests: bool = false,
    /// The program is built optimized by a profile (`rig build --pgo`,
    /// and `rig emit --pgo`, which shows that build's Zig): inlining holds
    /// the functions it chooses to the narrower limits (`inlining.Limits`).
    profiled: bool = false,
    /// Where the root's imports are: the root file's directory, or a
    /// directory root's parent (null for the current directory).
    import_dir: ?[]const u8 = null,
    /// The text of one file, when the caller holds it (the language
    /// server's open document), read in place of the file: the root, or
    /// a file of a directory module. The caller keeps it alive as long as
    /// the graph.
    held: ?Held = null,
    /// The decisions made once for the whole program (`table`).
    program: ?*program.Table = null,
    /// The program's one type store, made with the first module checked.
    types: ?*program.Types = null,
    /// The names of the methods std's prelude declares on the built-in
    /// types (`rig.preludeMethodNames`), read once from its source and
    /// given to the parser of every module (`preludeMethods`). Allocated,
    /// so it stays put when the graph is moved.
    prelude_methods: ?*std.StringHashMapUnmanaged(void) = null,

    pub const Held = struct { path: []const u8, text: []const u8 };

    pub const Error = std.mem.Allocator.Error;

    pub fn init(allocator: std.mem.Allocator, io: std.Io) ModuleGraph {
        return .{ .allocator = allocator, .io = io, .arena = std.heap.ArenaAllocator.init(allocator) };
    }

    pub fn deinit(self: *ModuleGraph) void {
        for (self.modules.items) |*m| {
            m.sema.deinit();
            self.allocator.destroy(m.sema);
            m.parser.deinit();
            self.allocator.destroy(m.parser);
            m.imports.deinit(self.allocator);
            m.shims.deinit(self.allocator);
        }
        self.modules.deinit(self.allocator);
        self.by_path.deinit(self.allocator);
        self.by_name.deinit(self.allocator);
        if (self.semas) |s| s.deinit(self.allocator);
        if (self.program) |t| t.deinit();
        if (self.types) |t| {
            t.deinit(self.allocator);
            self.allocator.destroy(t);
        }
        self.errors.deinit(self.allocator);
        self.arena.deinit();
    }

    pub fn root(self: *ModuleGraph) *Module {
        return &self.modules.items[0];
    }

    pub fn get(self: *ModuleGraph, id: ModuleId) *Module {
        return &self.modules.items[id - 1];
    }

    /// The program table, made on its first ask once every module is
    /// checked, which every module's context points at.
    pub fn table(self: *ModuleGraph) Error!*program.Table {
        const t = self.program orelse made: {
            const made = try self.arena.allocator().create(program.Table);
            made.* = .{ .allocator = self.allocator };
            self.program = made;
            break :made made;
        };
        for (self.modules.items) |m| m.sema.program = t;
        return t;
    }

    /// The program-wide decisions, made once every module of a program
    /// with no errors is checked, into the program table: which
    /// word-sized objects are held as one word (the whole program's views
    /// decide it), each enum an `exact` object holds its tag type, what is
    /// inlined (which reports a cycle of marked `inline` functions, which
    /// Zig cannot inline), what never returns, and the text tables.
    pub fn decide(self: *ModuleGraph) Error!void {
        const t1 = timing.start(self.timing);
        const t = try self.table();
        try program.decideWords(self.modules.items, t);
        try program.decideExactEnums(self.modules.items, t);
        try inlining.decide(self.allocator, self, inlining.max_size);
        try returns.decide(self.allocator, self);
        timing.stop(self.timing, .inlining, t1);
        for (self.modules.items) |m| for (m.sema.text_tables.items) |ref| try t.put(.text_tables, ref.module_id, ref.sym, {});
        try sema.reportLost(self.root().sema);
    }

    pub fn hasErrors(self: *const ModuleGraph) bool {
        if (self.errors.items.len > 0) return true;
        for (self.modules.items) |m| if (m.state != .checked or m.sema.hasErrors()) return true;
        return false;
    }

    /// Load and check the program rooted at `path`. Problems are recorded
    /// as diagnostics; the error set is only for resource failures.
    ///
    /// Loading walks the `use` declarations depth first with an explicit
    /// stack, so an import chain of any depth fits. A module is checked
    /// when it leaves the stack, after all of its imports; while on the
    /// stack it is `loading`, which is how a cycle is recognized.
    ///
    /// The root is a file, or a directory module (`isDirectory`), whose
    /// imports are then its siblings.
    pub fn loadRoot(self: *ModuleGraph, path: []const u8) Error!void {
        const root_id = if (self.isDirectory(path)) blk: {
            const shown = std.mem.trimEnd(u8, path, "/");
            const canonical = try self.realPath(path);
            const name = moduleName(canonical);
            const found = (try self.readDir(null, .{ .start = 0, .end = 0 }, .{}, if (shown.len == 0) "/" else shown, name)) orelse return;
            // Siblings are in the real parent. The spelled parent names
            // it unless the path ends in `.` or `..` or goes through a
            // link; then the real parent is used.
            const base = std.fs.path.basename(shown);
            const spelled = std.fs.path.dirname(shown);
            const same = !std.mem.eql(u8, base, ".") and !std.mem.eql(u8, base, "..") and std.mem.eql(u8, std.fs.path.basename(canonical), base) and
                std.mem.eql(u8, try self.realPath(spelled orelse "."), std.fs.path.dirname(canonical) orelse "/");
            self.import_dir = if (same) spelled else std.fs.path.dirname(canonical) orelse "/";
            break :blk try self.add(found.key, found.display, name, found.source, found.parts);
        } else blk: {
            self.import_dir = std.fs.path.dirname(path);
            const source = self.read(path) catch |err| {
                try self.errors.append(self.allocator, try self.arena.allocator().print("cannot read `{s}`: {s}", .{ path, fileError(err) }));
                return;
            };
            break :blk try self.add(try self.realPath(path), path, moduleName(path), source, &.{});
        };
        try self.loadFrom(root_id);
    }

    /// Load and check the standard library's module `std.NAME`, `dotted`
    /// being NAME, as the root, for `rig test std.NAME`: found in the
    /// library in use (`std_dir`, or the one embedded), and loaded as one
    /// of its modules, so its `extern zig` blocks bind; a directory
    /// module with its test files (`with_tests`).
    pub fn loadStdRoot(self: *ModuleGraph, dotted: []const u8) Error!void {
        const a = self.arena.allocator();
        const qualified = try a.print("std.{s}", .{dotted});
        var comps: std.ArrayList([]const u8) = .empty;
        var names = std.mem.splitScalar(u8, dotted, '.');
        while (names.next()) |c| {
            if (c.len == 0 or std.mem.findScalar(u8, c, '/') != null) {
                try self.errors.append(self.allocator, try a.print("the standard library has no module `{s}`", .{qualified}));
                return;
            }
            try comps.append(a, c);
        }
        const tree: Tree = if (self.std_dir) |d| .{ .dir = d, .std = true } else .{ .std = true, .embedded = true };
        const found = (try self.findModule(null, .{ .start = 0, .end = 0 }, tree, comps.items, qualified)) orelse return;
        const id = try self.add(found.key, found.display, qualified, found.source, found.parts);
        self.get(id).is_std = true;
        if (!try self.loadShims(id)) self.get(id).state = .failed;
        try self.loadFrom(id);
    }

    /// Load the imports of the root `root_id`, depth first, and check
    /// each module after its imports (`loadRoot`).
    fn loadFrom(self: *ModuleGraph, root_id: ModuleId) Error!void {
        const Frame = struct { id: ModuleId, next: usize = 0, ok: bool = true };
        var stack: std.ArrayList(Frame) = .empty;
        defer stack.deinit(self.allocator);
        if (self.get(root_id).state == .loading) try stack.append(self.allocator, .{ .id = root_id });
        while (stack.items.len > 0) {
            const top = &stack.items[stack.items.len - 1];
            const decls = ir.Module.decls(self.get(top.id).ir);
            if (top.next < decls.len) {
                const decl = decls[top.next];
                top.next += 1;
                if (!decl.isKind(.use)) continue;
                switch (try self.resolveUse(top.id, decl)) {
                    .failed => top.ok = false,
                    .loaded => {},
                    .added => |id| if (self.get(id).state == .loading) try stack.append(self.allocator, .{ .id = id }),
                }
                continue;
            }
            const done = stack.pop().?;
            const m = self.get(done.id);
            const imports_checked = for (m.imports.items) |imp| {
                const st = self.get(imp.target).state;
                if (st != .checked and st != .fixed) break false;
            } else true;
            if (done.ok and imports_checked) try self.check(done.id) else m.state = .failed;
        }
    }

    /// The root `rig check` checks for `path`, and whether with its test
    /// files. A directory is its own root. A file is part of its
    /// directory's module, which is then the root (its imports beside it,
    /// `loadRoot`, and with its test files when the file is one), unless
    /// the directory is a program's: one of its `.rig` files declares
    /// `sub main`, or `use`s a module the directory holds and its parent
    /// does not. A lone file is a root too, unless a `use` names a module
    /// beside the directory and not in it. A module path's first name is
    /// the module looked for, a file or a directory, and `use std.NAME`
    /// names one in a directory called `std`, the library's own. A file
    /// that does not parse is a root, as its parse errors are all it
    /// reports; another file that does not parse says nothing. The file
    /// itself is read first, so a program's root file is known from its
    /// own text.
    pub fn rootOf(self: *ModuleGraph, path: []const u8) Error!Root {
        if (self.isDirectory(path)) return .{ .path = path };
        const file_root: Root = .{ .path = path };
        const a = self.arena.allocator();
        const dir = std.fs.path.dirname(path) orelse ".";
        const canonical = try self.realPath(dir);
        const parent = std.fs.path.dirname(canonical) orelse return file_root;
        const is_std = std.mem.eql(u8, std.fs.path.basename(canonical), "std");
        const own = std.fs.path.basename(path);
        var names: std.ArrayList([]const u8) = .empty;
        try names.append(a, own);
        {
            var d = std.Io.Dir.cwd().openDir(self.io, dir, .{ .iterate = true }) catch return file_root;
            defer d.close(self.io);
            var it = d.iterate();
            while (it.next(self.io) catch return file_root) |entry| {
                if (!belongs(entry.name, true) or entry.name.len == 4 or std.mem.eql(u8, entry.name, own)) continue;
                const st = d.statFile(self.io, entry.name, .{}) catch continue;
                if (st.kind == .file) try names.append(a, try a.dupe(u8, entry.name));
            }
        }
        var beside = false;
        // One parser, reset for each file: a file's tree is read only in
        // its own turn, and nothing taken from it outlives that turn.
        var p = parser.Parser.init(self.allocator, "");
        defer p.deinit();
        for (names.items) |name| {
            const own_file = std.mem.eql(u8, name, own);
            const source = self.read(try std.fs.path.join(a, &.{ dir, name })) catch
                if (own_file) return file_root else continue;
            p.reset(source);
            const tree = p.parseProgram() catch |err| switch (err) {
                error.OutOfMemory => |e| return e,
                else => if (own_file) return file_root else continue,
            };
            if (declaresMain(source, tree)) return file_root;
            for (ir.Module.decls(tree)) |decl| {
                if (!decl.isKind(.use)) continue;
                const named = try UsePath.of(a, source, decl);
                if (named.builtin or (named.in_std and !is_std)) continue;
                const first = named.comps[0];
                const in_dir = try self.holdsModule(canonical, first);
                if (named.in_std) {
                    if (in_dir) return file_root;
                    continue;
                }
                const in_parent = try self.holdsModule(parent, first);
                if (in_dir and !in_parent) return file_root;
                if (in_parent and !in_dir) beside = true;
            }
        }
        if (names.items.len == 1 and !beside) return file_root;
        return .{ .path = dir, .tests = std.mem.endsWith(u8, own, "_test.rig") };
    }

    pub const Root = struct { path: []const u8, tests: bool = false };

    /// Whether `dir` holds a module `name`: `name.rig` or `name/`.
    fn holdsModule(self: *ModuleGraph, dir: []const u8, name: []const u8) Error!bool {
        const a = self.arena.allocator();
        const cwd = std.Io.Dir.cwd();
        if (cwd.statFile(self.io, try std.fs.path.join(a, &.{ dir, name }), .{})) |st| {
            if (st.kind == .directory) return true;
        } else |_| {}
        const file = try std.fs.path.join(a, &.{ dir, try a.print("{s}.rig", .{name}) });
        const st = cwd.statFile(self.io, file, .{}) catch return false;
        return st.kind == .file;
    }

    /// Resolve `use PATH` in module `id`: record the import, adding the
    /// module to the graph if it is new, or report why it cannot be
    /// imported.
    fn resolveUse(self: *ModuleGraph, id: ModuleId, decl: parser.Sexp) Error!union(enum) { failed, loaded, added: ModuleId } {
        const a = self.arena.allocator();
        const importer = self.get(id);
        const named = try UsePath.of(a, importer.source, decl);
        const builtin = named.builtin;
        const in_std = named.in_std;
        const comps = named.comps;
        const name = comps[comps.len - 1];
        const alias = ir.Use.alias(decl);
        const local_name = if (builtin) rig.builtin_binding_name else if (alias == .nil) name else rig.leafText(importer.source, alias.src);
        const at = importer.parser.span(decl);
        const file = sema.fileIndex(importer.parts, at.start);

        if (!builtin) for (comps) |c| if (std.mem.startsWith(u8, c, reserved_prefix)) {
            try self.errorAt(id, at, "module names starting with `{s}` are reserved for the compiler", .{reserved_prefix});
            return .failed;
        };
        // The prelude is every program's, and its names need no import.
        if (!builtin and in_std and comps.len == 1 and std.mem.eql(u8, comps[0], rig.builtin_module_name)) {
            try self.errorAt(id, at, "every program has `std.{s}`, its `Map` and `Set`, already: remove the `use`", .{rig.builtin_module_name});
            return .failed;
        }
        const dotted = try std.mem.join(a, ".", comps);
        // The standard library is self-contained: it never reaches a
        // program's files, whatever their names.
        if (importer.is_std and !in_std) {
            try self.errorAt(id, at, "a module of the standard library imports only other modules of it: `use std.{s}`", .{dotted});
            return .failed;
        }
        const qualified = if (in_std) try a.print("std.{s}", .{dotted}) else dotted;
        const target = self.by_name.get(qualified) orelse blk: {
            const tree: Tree = if (!in_std) .{ .dir = self.import_dir } else if (self.std_dir) |d| .{ .dir = d, .std = true } else .{ .std = true, .embedded = true };
            const found = (try self.findModule(id, at, tree, comps, qualified)) orelse return .failed;
            if (self.by_path.get(found.key)) |existing| break :blk existing;
            const added = try self.add(found.key, found.display, qualified, found.source, found.parts);
            if (in_std) {
                self.get(added).is_std = true;
                self.get(added).out_basename = try a.print("__rig_std_{s}.zig", .{dotted});
                if (!try self.loadShims(added)) self.get(added).state = .failed;
            }
            try self.get(id).imports.append(self.allocator, .{ .local_name = local_name, .target = added, .file = file });
            return .{ .added = added };
        };
        if (self.get(target).state == .loading) {
            try self.errorAt(id, at, "cyclic import: `{s}` is still being loaded when `{s}` imports it; modules may not import each other in a cycle: put the files that call each other in one module, a directory", .{ qualified, self.get(id).name });
            return .failed;
        }
        // Each file of a directory module says what it uses.
        for (self.get(id).imports.items) |imp| if (imp.target == target and imp.file == file and std.mem.eql(u8, imp.local_name, local_name)) {
            try self.errorAt(id, at, "`{s}` is already imported as `{s}`", .{ qualified, local_name });
            return .failed;
        };
        try self.get(id).imports.append(self.allocator, .{ .local_name = local_name, .target = target, .file = file });
        return .loaded;
    }

    /// The module path a `use` declaration names.
    const UsePath = struct {
        /// The names of the path, without `std`.
        comps: []const []const u8,
        /// A module of the standard library.
        in_std: bool,
        /// The module of the built-in types written in Rig, which the
        /// Parser wrapper has a module that names one use
        /// (`Parser.preludeUse`): of the standard library, and named by
        /// no program.
        builtin: bool,

        fn of(a: std.mem.Allocator, source: []const u8, decl: parser.Sexp) Error!UsePath {
            const path = ir.Use.name(decl);
            var names: std.ArrayList([]const u8) = .empty;
            var node = path;
            while (node.isKind(.member)) : (node = ir.Member.object(node)) try names.append(a, rig.leafText(source, ir.Member.name(node).src));
            try names.append(a, rig.leafText(source, node.src));
            std.mem.reverse([]const u8, names.items);
            if (rig.isBuiltinModuleLeaf(path)) {
                const comps = try a.alloc([]const u8, 1);
                comps[0] = rig.builtin_module_name;
                return .{ .comps = comps, .in_std = true, .builtin = true };
            }
            const in_std = names.items.len > 1 and std.mem.eql(u8, names.items[0], "std");
            return .{ .comps = if (!in_std) names.items else names.items[1..], .in_std = in_std, .builtin = false };
        }
    };

    /// Where a module path's files are: a directory of files (the
    /// program's root directory, or `$RIG_STD`), or the standard
    /// library embedded in the compiler (`dir` null).
    const Tree = struct {
        /// The directory; null for the current one.
        dir: ?[]const u8 = null,
        std: bool = false,
        /// The standard library embedded in the compiler.
        embedded: bool = false,

        /// `rel` under the tree, as a path to open.
        fn path(t: Tree, a: std.mem.Allocator, rel: []const u8) ![]const u8 {
            return if (t.dir) |d| std.fs.path.join(a, &.{ d, rel }) else a.dupe(u8, rel);
        }
    };

    const Found = struct { key: []const u8, display: []const u8, source: []const u8, parts: []const diag.Part };

    const Kind = enum { none, file, dir };

    /// What `rel` is in `tree`.
    fn kindIn(self: *ModuleGraph, tree: Tree, rel: []const u8) Error!Kind {
        if (tree.embedded) {
            if (std_lib.get(rel) != null) return .file;
            for (std_lib.files) |f| if (f[0].len > rel.len and std.mem.startsWith(u8, f[0], rel) and f[0][rel.len] == '/') return .dir;
            return .none;
        }
        const p = try tree.path(self.arena.allocator(), rel);
        const st = std.Io.Dir.cwd().statFile(self.io, p, .{}) catch return .none;
        return if (st.kind == .directory) .dir else .file;
    }

    /// The module `comps` names in `tree`, read and joined; null when
    /// there is none, which is reported at `at` in module `id`, or with
    /// no position when the module is the root (`id` null).
    fn findModule(self: *ModuleGraph, id: ?ModuleId, at: parser.Span, tree: Tree, comps: []const []const u8, qualified: []const u8) Error!?Found {
        const a = self.arena.allocator();
        const rel = try std.mem.join(a, "/", comps);
        const file = try a.print("{s}.rig", .{rel});
        if (tree.std and !tree.embedded) {
            var d = std.Io.Dir.cwd().openDir(self.io, tree.dir.?, .{}) catch {
                try self.dirError(id, at, "RIG_STD names `{s}`, which is not a directory", .{tree.dir.?});
                return null;
            };
            d.close(self.io);
        }
        const dir_kind = try self.kindIn(tree, rel);
        const file_kind = try self.kindIn(tree, file);
        if (comps.len > 1 and dir_kind != .dir) {
            const parent = try std.mem.join(a, "/", comps[0 .. comps.len - 1]);
            const shown = if (tree.std) try a.print("std.{s}", .{try std.mem.join(a, ".", comps[0 .. comps.len - 1])}) else try std.mem.join(a, ".", comps[0 .. comps.len - 1]);
            if (file_kind == .file) {
                try self.dirError(id, at, "`{s}` is part of module `{s}`; a module under `{s}/` is a directory, such as `{s}/`", .{ file, shown, parent, rel });
            } else if (tree.std) {
                try self.dirError(id, at, "the standard library has no module `{s}`: no directory {s}/", .{ qualified, rel });
            } else try self.dirError(id, at, "cannot read module `{s}`: no directory {s}/", .{ qualified, rel });
            return null;
        }
        if (comps.len == 1 and dir_kind == .dir and file_kind != .none) {
            try self.dirError(id, at, "module `{s}` is both the file `{s}` and the directory `{s}/`; keep one", .{ qualified, file, rel });
            return null;
        }
        if (dir_kind == .dir) return self.readDir(id, at, tree, rel, qualified);
        if (tree.std) {
            const found = self.readStd(file) catch |err| {
                try self.stdError(id, at, file, err);
                return null;
            } orelse {
                const hint = if (std.mem.eql(u8, comps[0], "iter"))
                    "; a chain counts and sums what it gives: `xs.filter(f).count()`, `(!it).sum()`"
                else if (std.mem.eql(u8, comps[0], "slices"))
                    "; a List's, an array's, and a slice's own methods, with no `use`, are `xs.contains(x)`, `xs.index_of(x)`, and `!xs.reverse()`"
                else
                    "";
                try self.dirError(id, at, "the standard library has no module `{s}`{s}", .{ comps[0], hint });
                return null;
            };
            return .{ .key = found.key, .display = found.display, .source = found.source, .parts = &.{} };
        }
        const name = comps[0];
        const display = try tree.path(a, file);
        const source = self.read(display) catch |err| {
            const hint = if (std.mem.eql(u8, name, "std")) "; a module of the standard library is `use std.NAME`" else "";
            try self.dirError(id, at, "cannot read module `{s}` ({s}): {s}{s}", .{ name, display, fileError(err), hint });
            return null;
        };
        const canonical = try self.realPath(display);
        const real = std.fs.path.basename(canonical);
        if (!std.mem.eql(u8, real, file)) {
            try self.dirError(id, at, "module `{s}` is the file `{s}`; import it by that name", .{ name, real });
            return null;
        }
        return .{ .key = canonical, .display = display, .source = source, .parts = &.{} };
    }

    /// The directory module at `rel` in `tree`: its `.rig` files, in the
    /// byte order of their names, joined into one source, each ending in
    /// a newline and without a byte order mark. `id` is the importing
    /// module, null for the root, the only directory module that has its
    /// test files, and only under `with_tests`.
    fn readDir(self: *ModuleGraph, id: ?ModuleId, at: parser.Span, tree: Tree, rel: []const u8, qualified: []const u8) Error!?Found {
        const a = self.arena.allocator();
        const own_tests = id == null and self.with_tests;
        const display_dir = if (tree.embedded) try a.print("std/{s}/", .{rel}) else try a.print("{s}/", .{try tree.path(a, rel)});
        var key: []const u8 = try a.print("<std>/{s}/", .{rel});
        var names: std.ArrayList([]const u8) = .empty;
        if (tree.embedded) {
            for (std_lib.files) |f| {
                const n = f[0];
                if (n.len > rel.len + 1 and std.mem.startsWith(u8, n, rel) and n[rel.len] == '/' and std.mem.findScalar(u8, n[rel.len + 1 ..], '/') == null) {
                    if (belongs(n[rel.len + 1 ..], own_tests)) try names.append(a, n[rel.len + 1 ..]);
                }
            }
        } else {
            const dir_path = try tree.path(a, rel);
            if (!tree.std) {
                // Each name of the path is spelled as on disk.
                const canonical = try self.realPath(dir_path);
                var parts = std.mem.splitBackwardsScalar(u8, canonical, std.fs.path.sep);
                var comps = std.mem.splitBackwardsScalar(u8, rel, '/');
                var wrong = false;
                while (comps.next()) |c| if (!std.mem.eql(u8, parts.next() orelse "", c)) {
                    wrong = true;
                };
                if (wrong and id != null) {
                    const n = std.mem.countScalar(u8, rel, '/') + 1;
                    var start = canonical.len;
                    var seen: usize = 0;
                    while (start > 0 and seen < n) : (start -= 1) {
                        if (canonical[start - 1] == std.fs.path.sep) seen += 1;
                        if (seen == n) break;
                    }
                    try self.dirError(id, at, "module `{s}` is the directory `{s}/`; import it by that name", .{ qualified, canonical[start..] });
                    return null;
                }
                key = try a.print("{s}/", .{canonical});
            }
            var d = std.Io.Dir.cwd().openDir(self.io, dir_path, .{ .iterate = true }) catch |err| {
                try self.dirError(id, at, "cannot read module `{s}` ({s}): {s}", .{ qualified, display_dir, fileError(err) });
                return null;
            };
            defer d.close(self.io);
            var it = d.iterate();
            while (it.next(self.io) catch |err| {
                try self.dirError(id, at, "cannot read module `{s}` ({s}): {s}", .{ qualified, display_dir, fileError(err) });
                return null;
            }) |entry| {
                if (!std.mem.endsWith(u8, entry.name, ".rig") or entry.name.len == 4 or !belongs(entry.name, own_tests)) continue;
                const st = d.statFile(self.io, entry.name, .{}) catch continue;
                if (st.kind != .file) continue;
                try names.append(a, try a.dupe(u8, entry.name));
            }
        }
        if (names.items.len == 0) {
            if (id == null) try self.dirError(id, at, "the directory `{s}` holds no `.rig` file", .{display_dir}) else try self.dirError(id, at, "module `{s}` is the directory `{s}`, which holds no `.rig` file", .{ qualified, display_dir });
            return null;
        }
        try stable.sort([]const u8, a, names.items, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.lt);
        var joined: std.ArrayList(u8) = .empty;
        var parts: std.ArrayList(diag.Part) = .empty;
        for (names.items) |n| {
            const shown = try a.print("{s}{s}", .{ display_dir, n });
            const text = if (tree.embedded) std_lib.get(try a.print("{s}/{s}", .{ rel, n })).? else self.read(shown) catch |err| {
                try self.dirError(id, at, "cannot read `{s}`: {s}", .{ shown, fileError(err) });
                return null;
            };
            const body = if (std.mem.startsWith(u8, text, "\xEF\xBB\xBF")) text[3..] else text;
            const newline: usize = @intFromBool(body.len > 0 and body[body.len - 1] != '\n');
            if (joined.items.len + body.len + newline > max_source_bytes) {
                try self.dirError(id, at, "module `{s}` is " ++ max_source_text ++ " or larger, past the most one module may hold; split it into modules", .{qualified});
                return null;
            }
            try parts.append(a, .{ .start = @intCast(joined.items.len), .path = shown });
            try joined.appendSlice(a, body);
            if (newline == 1) try joined.append(a, '\n');
        }
        return .{ .key = key, .display = display_dir, .source = joined.items, .parts = parts.items };
    }

    /// An error in finding or reading a module: at the `use` of module
    /// `id`, or, for the root, with no position.
    fn dirError(self: *ModuleGraph, id: ?ModuleId, at: parser.Span, comptime fmt: []const u8, args: anytype) Error!void {
        if (id) |i| return self.errorAt(i, at, fmt, args);
        try self.errors.append(self.allocator, try self.arena.allocator().print(fmt, args));
    }

    /// Whether `path` is a directory, which as a root is a directory
    /// module.
    fn isDirectory(self: *ModuleGraph, path: []const u8) bool {
        const st = std.Io.Dir.cwd().statFile(self.io, path, .{}) catch return false;
        return st.kind == .directory;
    }

    /// Whether a file of a directory belongs to its module: a test file,
    /// `name_test.rig`, only for the root of a build for `rig test`.
    fn belongs(name: []const u8, own_tests: bool) bool {
        return std.mem.endsWith(u8, name, ".rig") and (own_tests or !std.mem.endsWith(u8, name, "_test.rig"));
    }

    /// Read the Zig file of each `extern zig` block of the standard
    /// library's module `id`, and each Zig file of the standard library
    /// those import by its plain name (`@import("name.zig")`), which the
    /// package holds beside them; false if one cannot be.
    fn loadShims(self: *ModuleGraph, id: ModuleId) Error!bool {
        const m = self.get(id);
        if (m.ir == .nil) return true;
        var at: parser.Span = undefined;
        for (ir.Module.decls(m.ir)) |decl| {
            if (!decl.isKind(.zig_extern)) continue;
            const leaf = ir.ZigExtern.file(decl);
            at = m.parser.span(leaf);
            const quoted = rig.leafText(m.source, leaf.src);
            const file = quoted[1 .. quoted.len - 1];
            if (!plainZigFile(file)) {
                try self.errorAt(id, at, "`extern zig` names a Zig file of the standard library, `name.zig`", .{});
                return false;
            }
            // A directory module's files may each have a block of one file.
            for (self.get(id).shims.items) |shim| {
                if (std.mem.eql(u8, shim.name, file)) break;
            } else if (!try self.addShim(id, at, file)) return false;
        }
        var next: usize = 0;
        while (next < self.get(id).shims.items.len) : (next += 1) {
            var rest = self.get(id).shims.items[next].source;
            const import = "@import(\"";
            while (std.mem.find(u8, rest, import)) |k| {
                rest = rest[k + import.len ..];
                const file = rest[0 .. std.mem.findScalar(u8, rest, '"') orelse break];
                if (!plainZigFile(file)) continue;
                for (self.get(id).shims.items) |shim| {
                    if (std.mem.eql(u8, shim.name, file)) break;
                } else if (!try self.addShim(id, at, file)) return false;
            }
        }
        return true;
    }

    /// The Zig file `file` of the standard library and every file it
    /// imports, as shims (`loadShims`): what the package holds of std for
    /// the runtime's own use, `char.zig` for a slot padded by its
    /// characters (`emit.Emitter.uses_chars`). Null when std lacks one.
    pub fn stdZigFiles(self: *ModuleGraph, file: []const u8) !?[]const Shim {
        var out: std.ArrayList(Shim) = .empty;
        const a = self.arena.allocator();
        const first = (try self.readStd(file)) orelse return null;
        try out.append(a, .{ .name = file, .source = first.source });
        var next: usize = 0;
        while (next < out.items.len) : (next += 1) {
            var rest = out.items[next].source;
            const import = "@import(\"";
            while (std.mem.find(u8, rest, import)) |k| {
                rest = rest[k + import.len ..];
                const name = rest[0 .. std.mem.findScalar(u8, rest, '"') orelse break];
                if (!plainZigFile(name)) continue;
                for (out.items) |shim| {
                    if (std.mem.eql(u8, shim.name, name)) break;
                } else {
                    const found = (try self.readStd(name)) orelse return null;
                    try out.append(a, .{ .name = name, .source = found.source });
                }
            }
        }
        return out.items;
    }

    /// std.datetime's names file of its zone data, which it reads as a
    /// shim (`tzdb_names.zig`, imported by `datetime.zig`), so a std
    /// given by `$RIG_STD` gives its own; empty for any other module.
    fn zoneNames(m: *const Module) []const u8 {
        if (!m.is_std or !std.mem.eql(u8, m.name, "std.datetime")) return "";
        for (m.shims.items) |shim| if (std.mem.eql(u8, shim.name, "tzdb_names.zig")) return shim.source;
        return "";
    }

    /// Read `file` of the standard library as a shim of module `id`;
    /// false, with a diagnostic at `at`, if it cannot be.
    fn addShim(self: *ModuleGraph, id: ModuleId, at: parser.Span, file: []const u8) Error!bool {
        const found = self.readStd(file) catch |err| {
            try self.stdError(id, at, file, err);
            return false;
        } orelse {
            try self.errorAt(id, at, "the standard library has no Zig file `{s}`", .{file});
            return false;
        };
        try self.get(id).shims.append(self.allocator, .{ .name = file, .source = found.source });
        return true;
    }

    /// `name.zig`, with a name of letters, digits, and `_`.
    fn plainZigFile(file: []const u8) bool {
        const base = file[0..file.len -| 4];
        return std.mem.endsWith(u8, file, ".zig") and base.len > 0 and for (base) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '_') break false;
        } else true;
    }

    /// A file of the standard library: from `$RIG_STD` when it is set,
    /// else embedded in the compiler (null when there is no such file).
    /// `key` identifies the file in the graph, apart from every file of
    /// the program, even when `$RIG_STD` names the program's directory:
    /// a module is the standard library's or the program's, never both.
    /// `display` names it in diagnostics.
    fn readStd(self: *ModuleGraph, file: []const u8) !?struct { key: []const u8, display: []const u8, source: []const u8 } {
        const a = self.arena.allocator();
        const key = try a.print("<std>/{s}", .{file});
        const dir = self.std_dir orelse {
            const source = std_lib.get(file) orelse return null;
            return .{ .key = key, .display = try std.fs.path.join(a, &.{ "std", file }), .source = source };
        };
        const path = try std.fs.path.join(a, &.{ dir, file });
        const source = self.read(path) catch |err| switch (err) {
            error.FileNotFound => {
                var d = std.Io.Dir.cwd().openDir(self.io, dir, .{}) catch return error.NoStdDir;
                d.close(self.io);
                return null;
            },
            else => |e| return e,
        };
        return .{ .key = key, .display = path, .source = source };
    }

    /// The names of the methods std's prelude declares on the built-in
    /// types (`Parser.prelude_methods`), from its source, read once; none
    /// when it cannot be read, which its import then reports.
    fn preludeMethods(self: *ModuleGraph) Error!*const std.StringHashMapUnmanaged(void) {
        if (self.prelude_methods) |names| return names;
        const a = self.arena.allocator();
        const found = self.readStd(rig.builtin_module_name ++ ".rig") catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => null,
        };
        const names = try a.create(std.StringHashMapUnmanaged(void));
        names.* = if (found) |f| try rig.preludeMethodNames(a, f.source) else .empty;
        self.prelude_methods = names;
        return names;
    }

    /// Why a file of the standard library named `$RIG_STD` cannot be read.
    fn stdError(self: *ModuleGraph, id: ?ModuleId, at: parser.Span, file: []const u8, err: anyerror) Error!void {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        const dir = self.std_dir.?;
        if (err == error.NoStdDir) return self.dirError(id, at, "RIG_STD names `{s}`, which is not a directory", .{dir});
        try self.dirError(id, at, "cannot read `{s}/{s}` (RIG_STD): {s}", .{ dir, file, fileError(err) });
    }

    /// Add a module and parse it; a module that does not parse is
    /// `failed` at once.
    fn add(self: *ModuleGraph, canonical: []const u8, display: []const u8, name: []const u8, source: []const u8, parts: []const diag.Part) Error!ModuleId {
        const a = self.arena.allocator();
        const id: ModuleId = @intCast(self.modules.items.len + 1);
        const p = blk: {
            // Everything that can fail comes first; the graph owns the
            // module once it is registered.
            const out_basename = if (id == 1) root_zig else try a.print("{s}.zig", .{name});
            const semas = self.semas orelse semas: {
                const map = try a.create(sema.ModuleMap);
                map.* = .empty;
                self.semas = map;
                break :semas map;
            };
            try self.modules.ensureUnusedCapacity(self.allocator, 1);
            try self.by_path.ensureUnusedCapacity(self.allocator, 1);
            try self.by_name.ensureUnusedCapacity(self.allocator, 1);
            try semas.ensureUnusedCapacity(self.allocator, 1);
            const ctx = try self.allocator.create(sema.SemContext);
            errdefer self.allocator.destroy(ctx);
            ctx.* = try sema.SemContext.init(self.allocator, source);
            errdefer ctx.deinit();
            const ends = try a.alloc(u32, parts.len -| 1);
            if (parts.len > 1) for (ends, parts[1..]) |*e, part| {
                e.* = part.start;
            };
            const p = try self.allocator.create(parser.Parser);
            p.* = parser.Parser.initFiles(self.allocator, source, ends);
            p.prelude = std.mem.eql(u8, name, "std." ++ rig.builtin_module_name);
            p.base.lexer.fixes = try a.create(rig.Lexer.Fixes);
            p.base.lexer.fixes.?.* = .{};
            p.prelude_methods = try self.preludeMethods();

            self.modules.appendAssumeCapacity(.{
                .id = id,
                .path = canonical,
                .display = display,
                .name = name,
                .out_basename = out_basename,
                .source = source,
                .parts = parts,
                .parser = p,
                .sema = ctx,
            });
            self.by_path.putAssumeCapacity(canonical, id);
            self.by_name.putAssumeCapacity(name, id);
            semas.putAssumeCapacity(id, ctx);
            break :blk p;
        };

        const t0 = timing.start(self.timing);
        defer timing.stop(self.timing, .lex_parse, t0);
        self.get(id).ir = p.parseProgram() catch |err| switch (err) {
            error.ParseError => {
                const d = p.diagnostic();
                const n = self.get(id).sema.diagnostics.items.len;
                const message = if (p.lexError()) |e| (if (e.isHidden()) try self.get(id).sema.lexMessage(e, d.pos) else d.message) else d.message;
                try self.errorAt(id, .{ .start = d.pos, .end = d.end }, "{s}", .{message});
                if (p.lexError()) |e| try self.get(id).sema.tokenFix(n, e, d.pos, false);
                if (p.habit) |h| try self.get(id).sema.habitFix(n, h);
                for (p.moreDiagnostics()) |more| try self.errorAt(id, .{ .start = more.pos, .end = more.end }, "{s}", .{more.message});
                if (p.unclosedBracket()) |note| try self.get(id).sema.diagnostics.append(self.allocator, note);
                self.get(id).state = .failed;
                return id;
            },
            error.InputTooLarge => unreachable, // sources are at most `max_source_bytes`
            // `Lexer.next` returns each token it scans before it scans another.
            error.TokenEndUnknown => unreachable,
            else => |e| return e,
        };
        return id;
    }

    /// `text`, when a file read could hold it (`read`).
    fn sized(text: []const u8) error{StreamTooLong}![]const u8 {
        return if (text.len > max_source_bytes) error.StreamTooLong else text;
    }

    fn read(self: *ModuleGraph, path: []const u8) ![]const u8 {
        if (self.held) |h| if (std.mem.eql(u8, path, h.path) or
            std.mem.eql(u8, try std.fs.path.resolve(self.arena.allocator(), &.{path}), try std.fs.path.resolve(self.arena.allocator(), &.{h.path})))
            return sized(h.text);
        return std.Io.Dir.cwd().readFileAlloc(self.io, path, self.arena.allocator(), .limited(max_source_bytes + 1));
    }

    /// The real absolute path of a readable file, or, where the platform
    /// cannot tell (Linux without /proc), the path as resolved lexically.
    fn realPath(self: *ModuleGraph, path: []const u8) Error![]const u8 {
        const a = self.arena.allocator();
        return std.Io.Dir.cwd().realPathFileAlloc(self.io, path, a) catch |err| switch (err) {
            error.OutOfMemory => |e| return e,
            else => std.fs.path.resolve(a, &.{path}),
        };
    }

    /// Run sema and ownership on a parsed module whose imports are all
    /// checked or `fixed`. Below a `fixed` import, sema alone runs: the
    /// module is at best `fixed` itself.
    fn check(self: *ModuleGraph, id: ModuleId) Error!void {
        const m = self.get(id);
        const below_fixed = for (m.imports.items) |imp| {
            if (self.get(imp.target).state == .fixed) break true;
        } else false;
        var entries: std.ArrayList(sema.ImportEntry) = .empty;
        defer entries.deinit(self.allocator);
        for (m.imports.items) |imp| {
            try entries.append(self.allocator, .{ .local_name = imp.local_name, .sema = self.get(imp.target).sema, .module_id = imp.target, .file = imp.file });
        }

        const types = self.types orelse made: {
            const t = try self.allocator.create(program.Types);
            errdefer self.allocator.destroy(t);
            t.* = try program.Types.init(self.allocator);
            self.types = t;
            break :made t;
        };
        const opts: sema.CheckOptions = .{
            .types = types,
            .parser = m.parser,
            .imports = entries.items,
            .modules = self.semas.?,
            .name = m.name,
            .module_id = id,
            .is_root = id == 1,
            .zig_file = m.out_basename,
            .is_std = m.is_std,
            .zone_names = zoneNames(m),
            .timing = self.timing,
            .parts = m.parts,
            .below_fixed = below_fixed,
        };
        // `semas` holds this module's context too, the empty one of `add`
        // until the check is done: a walk of them all meets no freed one.
        const checked = try sema.check(self.allocator, m.source, m.ir, opts);
        m.sema.deinit();
        m.sema.* = checked;

        try self.checkEmbeds(id);

        // Ownership reads the types sema settled, so a module whose types
        // are wrong is not checked for ownership: its errors would follow
        // from the type errors, or be about code that means nothing yet.
        const copy_bounds = m.sema.onlyCopyBoundErrors();
        if ((diag.hasTypeErrorsIn(m.sema.diagnostics.items) and !copy_bounds) or below_fixed) {
            m.state = if (onlyResolvedFixes(m.sema.diagnostics.items)) .fixed else .failed;
            return;
        }
        const t0 = timing.start(self.timing);
        var own = try ownership.Checker.init(self.allocator, m.source, m.sema);
        // Freed before proofs run: the module's peak.
        var own_live = true;
        defer if (own_live) own.deinit();
        try own.check(m.ir);
        timing.stop(self.timing, .ownership, t0);
        const first: u32 = @intCast(m.sema.diagnostics.items.len);
        // A diagnostic about a node a rewrite wrote (a spread's field read)
        // is at the node's home in the source, as typecheck's are, and
        // said once there, not once for each field it gives.
        var skipping = false;
        for (own.diagnostics.items) |d_in| {
            var d = d_in;
            if (d.module == 0 and d.pos >= m.source.len) {
                const home = m.parser.homeOf(d.pos);
                d.pos = home;
                d.end = home;
            }
            if (d.severity == .note) {
                if (!skipping) try self.addDiagnostic(id, d);
                continue;
            }
            skipping = for (m.sema.diagnostics.items[first..]) |prev| {
                if (prev.severity == d.severity and prev.pos == d.pos and std.mem.eql(u8, prev.message, d.message)) break true;
            } else false;
            if (!skipping) try self.addDiagnostic(id, d);
        }
        m.own_ran = true;
        m.own_diags = .{ first, @intCast(m.sema.diagnostics.items.len) };
        const old_nones = try own.oldNones(self.allocator);
        defer self.allocator.free(old_nones);
        try m.sema.recordOwnership(own.ownPlainReqs(), old_nones);
        own.deinit();
        own_live = false;
        try sema.reportLost(m.sema);

        m.state = if (!m.sema.hasErrors()) .checked else if (copy_bounds and onlyResolvedFixes(m.sema.diagnostics.items)) .fixed else .failed;
        // Which tests are known to pass rests on the ownership checker's
        // acceptance (docs/internals/INTERNALS.md, "Proven checks").
        const t1 = timing.start(self.timing);
        if (m.state == .checked) {
            try proofs.check(m.sema, m.ir);
            try sema.reportLost(m.sema);
            if (m.sema.hasErrors()) m.state = .failed;
        }
        timing.stop(self.timing, .proofs, t1);
        // The module's LIR served its checks; emit lowers it again as it
        // writes it, so no more than one module's is held at once.
        if (m.sema.lowered) |*l| {
            l.deinit();
            m.sema.lowered = null;
        }
    }

    /// Find the file each `$embed` of module `id` names
    /// (`sema.EmbedSite`): its path, from the directory of the file that
    /// names it, stays under the program's directory (`import_dir`), as a
    /// `use` does, so a program is the files under that directory and
    /// builds the same wherever it is copied. The file is opened, so it
    /// can be read, and its size taken. A file embedded as text is read
    /// and checked to be UTF-8 (`SemContext.embed_bytes`); a file embedded as
    /// bytes is read only for the values of its records, else `rig
    /// build` reads it when it writes the package. Each found file is
    /// recorded with its place in the package (`Facts.embeds`).
    fn checkEmbeds(self: *ModuleGraph, id: ModuleId) Error!void {
        const m = self.get(id);
        const ctx = m.sema;
        if (ctx.embed_sites.items.len == 0) return;
        const a = ctx.arena.allocator();
        // The module's directory, from the program's: a file of a
        // directory module is in the directory named for it, and any
        // other module's file in the directory its path names.
        var dir: std.ArrayList([]const u8) = .empty;
        if (!m.is_std) {
            var names = std.mem.splitScalar(u8, m.name, '.');
            while (names.next()) |n| try dir.append(a, n);
            if (m.parts.len == 0) _ = dir.pop();
        }
        for (ctx.embed_sites.items) |*site| {
            const at: parser.Span = .{ .start = site.start, .end = site.end };
            const naming = if (m.parts.len > 0) m.parts[sema.fileIndex(m.parts, site.start)].path else m.display;
            const shown = std.zig.fmtString(site.path);
            if (m.is_std) {
                try self.errorAt(id, at, "$embed: a module of the standard library embeds no file", .{});
                continue;
            }
            if (site.path.len == 0) {
                try self.errorAt(id, at, "$embed: the path is empty; name the file from the directory of {s}", .{naming});
                continue;
            }
            if (site.path[0] == '/') {
                try self.errorAt(id, at, "$embed: \"{f}\" is an absolute path; name the file from the directory of {s}", .{ shown, naming });
                continue;
            }
            if (std.mem.findAny(u8, site.path, "\\\x00") != null) {
                try self.errorAt(id, at, "$embed: \"{f}\" holds a backslash or a zero byte; write `/` between the names of a path", .{shown});
                continue;
            }
            var comps: std.ArrayList([]const u8) = .empty;
            try comps.appendSlice(a, dir.items);
            var leaves = false;
            var it = std.mem.tokenizeScalar(u8, site.path, '/');
            while (it.next()) |c| {
                if (std.mem.eql(u8, c, ".")) continue;
                if (std.mem.eql(u8, c, "..")) {
                    if (comps.pop() == null) leaves = true;
                } else try comps.append(a, c);
            }
            if (leaves) {
                try self.errorAt(id, at, "$embed: \"{f}\" leaves the program's directory, {s}; a program embeds only the files under the directory of its root, where its modules are", .{ shown, self.import_dir orelse "." });
                continue;
            }
            const rel = try std.mem.join(a, "/", comps.items);
            const file = if (self.import_dir) |d| try std.fs.path.join(a, &.{ d, rel }) else rel;
            const size = self.embedSize(file) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                try self.errorAt(id, at, "$embed: cannot read \"{f}\" ({s}), relative to {s}", .{ shown, fileError(err), naming });
                continue;
            };
            if (size > max_source_bytes) {
                try self.errorAt(id, at, "$embed: cannot read \"{f}\" ({s}), relative to {s}", .{ shown, fileError(error.StreamTooLong), naming });
                continue;
            }
            for (ctx.embed_records.items) |r| if (r.node == site.node) {
                if (size % r.size != 0) {
                    try self.errorAt(id, at, "`{s}` reads whole `{s}`s, {d} bytes each, and \"{f}\" holds {d} bytes", .{ r.method, r.shown, r.size, shown, size });
                    continue;
                }
                if (r.checks.len == 0) continue;
                const bytes = site.bytes orelse std.Io.Dir.cwd().readFileAlloc(self.io, file, a, .limited(max_source_bytes + 1)) catch |err| {
                    if (err == error.OutOfMemory) return error.OutOfMemory;
                    try self.errorAt(id, at, "$embed: cannot read \"{f}\" ({s}), relative to {s}", .{ shown, fileError(err), naming });
                    continue;
                };
                site.bytes = bytes;
                if (badRecordValue(bytes, r)) |bad| {
                    const c = r.checks[bad.check];
                    const part = if (c.path.len == 0)
                        try a.print("record {d}", .{bad.record})
                    else blk: {
                        const place = try std.mem.replaceOwned(u8, a, c.path, "#", try a.print("{d}", .{bad.index}));
                        break :blk try a.print("{s} `{s}` of record {d}", .{ if (place[0] == '[') "element" else "field", place, bad.record });
                    };
                    const why = switch (c.values) {
                        .boolean => try a.print("a `{s}` is only 0 or 1", .{c.not.shown}),
                        .below, .set => try a.print("no variant of `{s}` has that value", .{c.not.shown}),
                    };
                    try self.errorAt(id, at, "`{s}` reads whole `{s}`s from \"{f}\": {s} (byte {d}) holds {d}, and {s}", .{ r.method, r.shown, shown, part, bad.at, bad.value, why });
                }
            };
            // Where bytes do not go, the file is text, which is UTF-8:
            // checked here, once, so a program pays nothing for it when
            // it runs, and `rig build` writes these bytes it read.
            if (!ctx.embed_bytes.contains(site.node)) {
                const bytes = site.bytes orelse std.Io.Dir.cwd().readFileAlloc(self.io, file, a, .limited(max_source_bytes + 1)) catch |err| {
                    if (err == error.OutOfMemory) return error.OutOfMemory;
                    try self.errorAt(id, at, "$embed: cannot read \"{f}\" ({s}), relative to {s}", .{ shown, fileError(err), naming });
                    continue;
                };
                site.bytes = bytes;
                if (badUtf8(bytes)) |bad| {
                    const why = try bad.say(a, bytes);
                    try self.errorAt(id, at, "$embed: \"{f}\" is no text: text is UTF-8, and {s}; an `$embed` is bytes as an argument where a `[]U8` goes, or of `extend_from_bytes` (a `List[U8]`)", .{ shown, why });
                }
            }
            site.file = file;
            site.place = try a.print("{s}/{s}", .{ sema.embed_dir, rel });
            try ctx.putIn(.modules, .embeds, site.node, site.place);
        }
    }

    /// The first value in `bytes`, records of `r.size` bytes each, that
    /// no `Bool` or variant of a part `r.checks` names holds: which check,
    /// record, and element of the check's count, at which byte, and the
    /// value, read in the machine's byte order as the runtime reads it.
    fn badRecordValue(bytes: []const u8, r: sema.EmbedRecord) ?struct { check: usize, record: u64, index: u64, at: u64, value: u64 } {
        var record: u64 = 0;
        var base: u64 = 0;
        while (base < bytes.len) : ({
            base += r.size;
            record += 1;
        }) for (r.checks, 0..) |c, k| for (0..c.count) |i| {
            const at = base + c.at + i * c.stride;
            const b = bytes[at..][0..c.size];
            const v: u64 = switch (c.size) {
                1 => b[0],
                2 => std.mem.readInt(u16, b[0..2], native_endian),
                4 => std.mem.readInt(u32, b[0..4], native_endian),
                else => std.mem.readInt(u64, b[0..8], native_endian),
            };
            const ok = switch (c.values) {
                .boolean => v <= 1,
                .below => |n| v < n,
                .set => |set| std.mem.findScalar(u64, set, v) != null,
            };
            if (!ok) return .{ .check = k, .record = record, .index = i, .at = at, .value = v };
        };
        return null;
    }

    /// Where `bytes` first stop being UTF-8: the byte a rune starts at,
    /// and what is wrong with it. Null when they are UTF-8.
    fn badUtf8(bytes: []const u8) ?BadUtf8 {
        if (std.unicode.utf8ValidateSlice(bytes)) return null;
        var i: usize = 0;
        while (i < bytes.len) {
            const c = bytes[i];
            const n: usize = switch (c) {
                0x00...0x7f => {
                    i += 1;
                    continue;
                },
                0xc0...0xdf => 2,
                0xe0...0xef => 3,
                0xf0...0xf4 => 4,
                else => return .{ .at = i, .why = .starts_none },
            };
            for (1..n) |k| {
                if (i + k == bytes.len) return .{ .at = i, .why = .ends_inside };
                if (bytes[i + k] & 0xc0 != 0x80) return .{ .at = i, .why = .{ .cut = i + k } };
            }
            const seq = bytes[i..][0..n];
            var cp: u32 = c & (@as(u8, 0x7f) >> @intCast(n));
            for (seq[1..]) |b| cp = cp << 6 | (b & 0x3f);
            const least: u32 = switch (n) {
                2 => 0x80,
                3 => 0x800,
                else => 0x10000,
            };
            if (cp < least) return .{ .at = i, .why = .{ .overlong = cp } };
            if (cp >= 0xd800 and cp <= 0xdfff) return .{ .at = i, .why = .{ .surrogate = cp } };
            if (cp > 0x10ffff) return .{ .at = i, .why = .too_large };
            i += n;
        }
        return null;
    }

    const BadUtf8 = struct {
        at: usize,
        why: union(enum) {
            /// A byte no rune starts with: one that continues a rune, or
            /// past `0xf4`.
            starts_none,
            /// The file ends before the rune's last byte.
            ends_inside,
            /// The byte, at this index, that does not continue the rune.
            cut: usize,
            /// A rune written in more bytes than it takes.
            overlong: u32,
            /// U+D800 to U+DFFF, UTF-16's halves, which UTF-8 never holds.
            surrogate: u32,
            /// Past U+10FFFF.
            too_large,
        },

        fn say(bad: BadUtf8, a: std.mem.Allocator, bytes: []const u8) ![]const u8 {
            const at = bad.at;
            return switch (bad.why) {
                .starts_none => a.print("byte {d} (0x{x:0>2}) starts no rune", .{ at, bytes[at] }),
                .ends_inside => a.print("the file ends inside the rune that starts at byte {d} (0x{x:0>2})", .{ at, bytes[at] }),
                .cut => |k| a.print("the rune that starts at byte {d} (0x{x:0>2}) is cut short at byte {d} (0x{x:0>2})", .{ at, bytes[at], k, bytes[k] }),
                .overlong => |cp| a.print("byte {d} (0x{x:0>2}) starts an overlong rune, U+{X:0>4} in more bytes than it takes", .{ at, bytes[at], cp }),
                .surrogate => |cp| a.print("byte {d} (0x{x:0>2}) starts a surrogate, U+{X:0>4}, which UTF-8 never holds", .{ at, bytes[at], cp }),
                .too_large => a.print("byte {d} (0x{x:0>2}) starts a rune past U+10FFFF", .{ at, bytes[at] }),
            };
        }
    };

    /// The size of the file at `path`, opened to read.
    fn embedSize(self: *ModuleGraph, path: []const u8) !u64 {
        const f = try std.Io.Dir.cwd().openFile(self.io, path, .{});
        defer f.close(self.io);
        const st = try f.stat(self.io);
        if (st.kind == .directory) return error.IsDir;
        return st.size;
    }

    fn errorAt(self: *ModuleGraph, id: ModuleId, at: parser.Span, comptime fmt: []const u8, args: anytype) Error!void {
        const m = self.get(id);
        const message = try m.sema.arena.allocator().print(fmt, args);
        try m.sema.diagnostics.append(self.allocator, .{ .severity = .@"error", .pos = at.start, .end = at.end, .message = message });
    }

    /// Adds the ownership checker's diagnostic `d` to module `id`'s,
    /// in the module's arena, with its fix (an ownership error that a
    /// generic states its bounds carries one, `sema.statedError`).
    fn addDiagnostic(self: *ModuleGraph, id: ModuleId, d: sema.Diagnostic) Error!void {
        const m = self.get(id);
        const a = m.sema.arena.allocator();
        const owned = try a.dupe(u8, d.message);
        const fix: ?*const diag.Fix = if (d.fix) |f| blk: {
            const edits = try a.alloc(diag.Edit, f.edits.len);
            for (edits, f.edits) |*e, from| e.* = .{ .start = from.start, .end = from.end, .text = try a.dupe(u8, from.text) };
            const out = try a.create(diag.Fix);
            out.* = .{ .rule = f.rule, .kind = f.kind, .resolved = f.resolved, .edits = edits };
            break :blk out;
        } else null;
        try m.sema.diagnostics.append(self.allocator, .{ .severity = d.severity, .pos = d.pos, .end = d.end, .message = owned, .module = d.module, .fix = fix });
    }

    /// Write every diagnostic, as `path:line:col: error: message`, up to
    /// `diag.max_errors` errors. A note about another module's code
    /// names that module's file.
    pub fn writeAllDiagnostics(self: *const ModuleGraph, w: *std.Io.Writer) !void {
        for (self.errors.items) |message| try w.print("error: {s}\n", .{message});
        const files = try self.allocator.alloc(diag.File, self.modules.items.len);
        defer self.allocator.free(files);
        for (self.modules.items, files) |m, *f| f.* = .{ .source = m.source, .path = m.display, .parts = m.parts };
        var budget: u32 = diag.max_errors;
        var hidden: u32 = 0;
        for (self.modules.items, files) |m, home| hidden += try diag.writeSome(m.sema.diagnostics.items, home, files, w, &budget);
        if (hidden > 0) try w.print("{d} more error{s} not shown\n", .{ hidden, if (hidden == 1) "" else "s" });
    }

    /// Write every error as one JSON document, `rig check --fixes=json`:
    /// those of the program's own modules that carry a fix under
    /// `fixes`, each with its rule, kind, and edits, and the rest under
    /// `errors`; the warnings of the program's own modules under
    /// `warnings`, `"severity": "warning"`, with their fix as a fix's
    /// entry has it, if they carry one; notes are left out, and nothing
    /// is capped. An edit's `start` and `end` are byte offsets into its
    /// file as it is on disk, and a position's line and column are
    /// 1-based, as `rig check` prints them. An edit an earlier fix of the
    /// module makes already (two errors fixed by one added `use`) is
    /// written once, with the first: a later exact fix may list no edits.
    pub fn writeFixesJson(self: *const ModuleGraph, w: *std.Io.Writer, version: []const u8) !void {
        try w.writeAll("{\"rig\": ");
        try writeJsonString(w, version);
        try w.writeAll(",\n\"fixes\": [");
        var first = true;
        var written: std.ArrayList(diag.Edit) = .empty;
        defer written.deinit(self.allocator);
        for (self.modules.items) |m| {
            if (m.is_std) continue;
            const file: diag.File = .{ .source = m.source, .path = m.display, .parts = m.parts };
            written.clearRetainingCapacity();
            for (m.sema.diagnostics.items) |d| {
                if (d.fix == null or d.severity != .@"error" or d.module != 0) continue;
                try w.writeAll(if (first) "\n" else ",\n");
                first = false;
                try writeJsonFix(w, file, d, &written, self.allocator);
            }
        }
        try w.writeAll("],\n\"errors\": [");
        first = true;
        for (self.errors.items) |message| {
            try w.writeAll(if (first) "\n{\"file\": \"\", \"line\": 0, \"col\": 0, \"message\": " else ",\n{\"file\": \"\", \"line\": 0, \"col\": 0, \"message\": ");
            first = false;
            try writeJsonString(w, message);
            try w.writeAll("}");
        }
        const files = try self.allocator.alloc(diag.File, self.modules.items.len);
        defer self.allocator.free(files);
        for (self.modules.items, files) |m, *f| f.* = .{ .source = m.source, .path = m.display, .parts = m.parts };
        for (self.modules.items, files) |m, home| {
            for (m.sema.diagnostics.items) |d| {
                if (d.severity != .@"error") continue;
                if (d.fix != null and !m.is_std and d.module == 0) continue;
                const file = if (d.module != 0 and d.module <= files.len) files[d.module - 1] else home;
                try w.writeAll(if (first) "\n{" else ",\n{");
                first = false;
                try writeJsonPlace(w, file.locate(d.pos), d.pos);
                try w.writeAll(", \"message\": ");
                try writeJsonString(w, d.message);
                try w.writeAll("}");
            }
        }
        try w.writeAll("],\n\"warnings\": [");
        first = true;
        for (self.modules.items, files) |m, file| {
            if (m.is_std) continue;
            written.clearRetainingCapacity();
            for (m.sema.diagnostics.items) |d| {
                if (d.severity != .warning or d.module != 0) continue;
                try w.writeAll(if (first) "\n" else ",\n");
                first = false;
                if (d.fix != null) {
                    try writeJsonFix(w, file, d, &written, self.allocator);
                    continue;
                }
                try w.writeAll("{\"severity\": \"warning\", ");
                try writeJsonPlace(w, file.locate(d.pos), d.pos);
                try w.writeAll(", \"message\": ");
                try writeJsonString(w, d.message);
                try w.writeAll("}");
            }
        }
        try w.writeAll("]}\n");
    }
};

/// The entry of diagnostic `d` of the module of `file`, which carries a
/// fix: its rule, kind, severity, place, message, and edits. An edit in
/// `written` already is left out; each written is added to it.
fn writeJsonFix(w: *std.Io.Writer, file: diag.File, d: diag.Diagnostic, written: *std.ArrayList(diag.Edit), allocator: std.mem.Allocator) !void {
    const fix = d.fix.?;
    try w.writeAll("{\"rule\": ");
    try writeJsonString(w, fix.rule);
    try w.print(", \"kind\": \"{s}\", \"severity\": \"{s}\", \"resolved\": {s}, ", .{ @tagName(fix.kind), @tagName(d.severity), if (fix.resolved) "true" else "false" });
    try writeJsonPlace(w, file.locate(d.pos), d.pos);
    try w.writeAll(", \"message\": ");
    try writeJsonString(w, d.message);
    try w.writeAll(", \"edits\": [");
    var k: usize = 0;
    edits: for (fix.edits) |e| {
        for (written.items) |o| if (o.start == e.start and o.end == e.end and std.mem.eql(u8, o.text, e.text)) continue :edits;
        try written.append(allocator, e);
        const at = file.locate(e.start);
        try w.writeAll(if (k == 0) "{\"file\": " else ", {\"file\": ");
        k += 1;
        try writeJsonString(w, at.path);
        try w.print(", \"start\": {d}, \"end\": {d}, \"text\": ", .{ e.start - at.start, e.end - at.start });
        try writeJsonString(w, e.text);
        try w.writeAll("}");
    }
    try w.writeAll("]}");
}

/// `"file": …, "line": …, "col": …` of `pos`, in the file `in` is.
fn writeJsonPlace(w: *std.Io.Writer, in: diag.Located, pos: u32) !void {
    try w.writeAll("\"file\": ");
    try writeJsonString(w, in.path);
    const lc = diag.lineCol(in.text, pos -| in.start);
    try w.print(", \"line\": {d}, \"col\": {d}", .{ lc.line, lc.col });
}

/// `s` as a JSON string. A byte that starts no valid UTF-8 sequence (a
/// string literal's raw `\xff`, quoted in a message) is written as
/// U+FFFD, so the document is valid UTF-8.
fn writeJsonString(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c >= 0x80) {
            const len = std.unicode.utf8ByteSequenceLength(c) catch 0;
            if (len > 0 and i + len <= s.len and std.unicode.utf8ValidateSlice(s[i .. i + len])) {
                try w.writeAll(s[i .. i + len]);
                i += len;
            } else {
                try w.writeAll("\u{FFFD}");
                i += 1;
            }
            continue;
        }
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\t' => try w.writeAll("\\t"),
            '\r' => try w.writeAll("\\r"),
            0...8, 11, 12, 14...0x1f, 0x7f => try w.print("\\u{x:0>4}", .{c}),
            else => try w.writeByte(c),
        }
        i += 1;
    }
    try w.writeByte('"');
}


/// Whether every error in `items` but a lint is an exact fix the check
/// resolved (`diag.Fix.resolved`): the module is `fixed`, not `failed`.
fn onlyResolvedFixes(items: []const diag.Diagnostic) bool {
    for (items) |d| {
        if (d.severity != .@"error" or d.lint) continue;
        const fix = d.fix orelse return false;
        if (!fix.resolved) return false;
    }
    return true;
}

test "a JSON string escapes what JSON must, and writes a bad UTF-8 byte as U+FFFD" {
    var buf: [64]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try writeJsonString(&w, "a\"\\\n\x01é\xffb\xe2\x82");
    try std.testing.expectEqualStrings("\"a\\\"\\\\\\n\\u0001é\u{FFFD}b\u{FFFD}\u{FFFD}\"", w.buffered());
}

/// Whether a module's tree declares `main`, a program's entry.
pub fn declaresMain(source: []const u8, tree: parser.Sexp) bool {
    if (tree == .nil) return false;
    for (ir.Module.decls(tree)) |top| {
        const decl = if (top.isKind(.@"pub")) ir.Pub.decl(top) else top;
        if (!decl.isKind(.sub) and !decl.isKind(.fun)) continue;
        if (std.mem.eql(u8, rig.leafText(source, ir.get(decl, .name).src), "main")) return true;
    }
    return false;
}

/// `dir/name.rig` → `name`.
fn moduleName(path: []const u8) []const u8 {
    const base = std.fs.path.basename(path);
    return if (std.mem.endsWith(u8, base, ".rig")) base[0 .. base.len - 4] else base;
}

/// Why a source file cannot be read, as a reader would say it.
pub fn fileError(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "no such file",
        error.IsDir => "it is a directory",
        error.NotDir => "a component of the path is not a directory",
        error.AccessDenied, error.PermissionDenied => "permission denied",
        error.StreamTooLong => "the file is " ++ max_source_text ++ " or larger",
        else => @errorName(err),
    };
}

test "a source of the most bytes a module holds is read, and one byte more is not" {
    // `sized` reads only the length: no byte of these is there.
    const none: [*]const u8 = @ptrFromInt(std.heap.page_size_min);
    try std.testing.expectEqual(max_source_bytes, (try ModuleGraph.sized(none[0..max_source_bytes])).len);
    try std.testing.expectError(error.StreamTooLong, ModuleGraph.sized(none[0 .. max_source_bytes + 1]));
    try std.testing.expectEqualStrings("the file is 2 GiB or larger", fileError(error.StreamTooLong));
}

test "moduleName strips the directory and .rig" {
    try std.testing.expectEqualStrings("baz", moduleName("/foo/bar/baz.rig"));
}

test "a field std adds to a member of an open error set has a default" {
    // A program builds a member of an open set by naming its fields
    // (SPEC, "Errors"), so a field std adds later must have a default, or
    // that program stops building. These are the fields without one that
    // std's open sets held at 0.7.0, by module, set, and member; any other
    // field of an open set's member has a default. (A member std adds
    // later is new to every program: its own fields may join this list.)
    const before = [_][]const u8{
        "file.Error.not_found.path",      "file.Error.already_exists.path", "file.Error.denied.path",
        "file.Error.not_permitted.path",  "file.Error.read_only.path",      "file.Error.not_directory.path",
        "file.Error.is_directory.path",   "file.Error.not_empty.path",      "file.Error.link_loop.path",
        "file.Error.name_too_long.path",  "file.Error.busy.path",           "file.Error.cross_device.path",
        "file.Error.no_space.path",       "file.Error.invalid.path",        "file.Error.bad_descriptor.path",
        "file.Error.broken_pipe.path",    "file.Error.io.path",             "file.Error.failed.path",
        "net.Error.invalid.address",      "net.Error.in_use.address",       "net.Error.refused.address",
        "net.Error.reset.address",        "net.Error.closed.address",       "net.Error.failed.address",
        "json.Error.empty.at",            "json.Error.empty.line",          "json.Error.empty.column",
        "json.Error.unexpected.at",       "json.Error.unexpected.line",     "json.Error.unexpected.column",
        "json.Error.eof.at",              "json.Error.eof.line",            "json.Error.eof.column",
        "json.Error.number.at",           "json.Error.number.line",         "json.Error.number.column",
        "json.Error.range.at",            "json.Error.range.line",          "json.Error.range.column",
        "json.Error.escape.at",           "json.Error.escape.line",         "json.Error.escape.column",
        "json.Error.surrogate.at",        "json.Error.surrogate.line",      "json.Error.surrogate.column",
        "json.Error.control.at",          "json.Error.control.line",        "json.Error.control.column",
        "json.Error.utf8.at",             "json.Error.utf8.line",           "json.Error.utf8.column",
        "json.Error.trailing.at",         "json.Error.trailing.line",       "json.Error.trailing.column",
        "json.Error.depth.at",            "json.Error.depth.line",          "json.Error.depth.column",
        "json.Error.too_large.at",        "json.Error.too_large.line",      "json.Error.too_large.column",
    };
    const a = std.testing.allocator;
    var p = parser.Parser.init(a, "");
    defer p.deinit();
    var seen: [before.len]bool = @splat(false);
    var open_sets: usize = 0;
    for (std_lib.files) |entry| {
        const path, const source = entry;
        if (!std.mem.endsWith(u8, path, ".rig")) continue;
        // A module's name as a program uses it: a directory module's,
        // for a file in its directory.
        const module = std.fs.path.basename(std.fs.path.dirname(path) orelse path[0 .. path.len - ".rig".len]);
        p.reset(source);
        p.prelude = std.mem.eql(u8, path, rig.builtin_module_name ++ ".rig");
        const tree = try p.parseProgram();
        for (ir.Module.decls(tree)) |d0| {
            const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
            if (!d.isKind(.errors) or ir.Errors.open(d) == .nil) continue;
            open_sets += 1;
            const set = rig.leafText(source, ir.Errors.name(d).src);
            for (ir.Errors.members(d)) |m| {
                if (!m.isKind(.variant)) continue;
                const member = rig.leafText(source, ir.Variant.name(m).src);
                for (ir.Variant.params(m).items()) |f| {
                    if (f.isKind(.default)) continue;
                    const field = rig.leafText(source, ir.get(f, .name).src);
                    const name = try std.fmt.allocPrint(a, "{s}.{s}.{s}.{s}", .{ module, set, member, field });
                    defer a.free(name);
                    const i = for (before, 0..) |b, i| {
                        if (std.mem.eql(u8, b, name)) break i;
                    } else {
                        std.debug.print("field `{s}` of std's open set has no default: give it one, so a program that builds the member by name keeps building, or, if std adds the member itself here, add the field to `before`, as no program builds it yet\n", .{name});
                        return error.TestUnexpectedResult;
                    };
                    seen[i] = true;
                }
            }
        }
    }
    try std.testing.expect(open_sets >= 7);
    // A field of the list that has gone, or has a default now, leaves it.
    for (before, seen) |b, s| if (!s) {
        std.debug.print("`{s}` is no field without a default of std's open sets: take it off the list\n", .{b});
        return error.TestUnexpectedResult;
    };
}

/// The program `source` is, loaded and checked as `rig check` does, with
/// the ownership checker's errors in its root's `sema.diagnostics`.
fn checkedText(source: []const u8) !ModuleGraph {
    var graph = ModuleGraph.init(std.testing.allocator, std.testing.io);
    errdefer graph.deinit();
    const path = "no-such-directory/program.rig";
    graph.held = .{ .path = path, .text = source };
    try graph.loadRoot(path);
    return graph;
}

test "a module's check meets no freed context, its own from before the check included" {
    // `sema.check` asserts it of every entry. Where one was freed, its
    // counts read as set: the program took a bit for each `$plain` a generic
    // body asks, though none asks.
    var graph = try checkedText(
        \\obj Bag[T]
        \\  v: T
        \\
        \\sub main()
        \\  b = Bag(v: 1)
        \\  print(b.v)
        \\
    );
    defer graph.deinit();
    const root = graph.get(1);
    try std.testing.expect(root.state == .checked);
    var it = graph.semas.?.valueIterator();
    const others = while (it.next()) |m| {
        try std.testing.expect(!m.*.freed);
        if (m.* != root.sema and m.*.plain_bits.count() > 0) break true;
    } else false;
    try std.testing.expectEqual(others, root.sema.uses_plain_bits);
}

/// `text`, a type as Rig writes it, with each of the type's parameters
/// `names` as an argument: a value's as 4, a table's key as `key`, and
/// any other as `value`.
fn withArgs(arena: std.mem.Allocator, text: []const u8, names: []const []const u8, key: []const u8, value: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        var end = i;
        while (end < text.len and (std.ascii.isAlphanumeric(text[end]) or text[end] == '_')) end += 1;
        if (end == i) end += 1;
        const word = text[i..end];
        const named = for (names) |n| {
            if (std.mem.eql(u8, n, word)) break true;
        } else false;
        try out.appendSlice(arena, if (!named) word else if (std.ascii.isLower(word[0])) "4" else if (std.mem.eql(u8, word, "K")) key else value);
        i = end;
    }
    return out.items;
}

test "an associated type is kept only where the same question has the same answer" {
    var graph = try checkedText(
        \\api Mk
        \\  type Item
        \\
        \\  fun make(?@) -> Item from @
        \\
        \\obj Z: Mk
        \\  n: Int
        \\
        \\  fun make(?@) -> Int
        \\    @n
        \\
        \\sub main()
        \\  print(1)
        \\
    );
    defer graph.deinit();
    try std.testing.expect(!graph.hasErrors());
    const ctx = graph.root().sema;
    const z = try ctx.intern(.{ .nominal = ctx.ref(ctx.lookup(sema.module_scope, "Z").?) });
    const api = ctx.ref(ctx.lookup(sema.module_scope, "Mk").?);
    const asked: sema.AssocAsked = .{ .ty = z, .api = .{ .module_id = api.module_id, .sym = api.sym } };
    const of: sema.AssocApi = .{ .user = .{ .api = asked.api, .via = asked.api } };
    try std.testing.expectEqual(@as(?sema.TypeId, ctx.types.int_id), try sema.assocType(ctx, z, of, "Item"));
    try std.testing.expect(ctx.assoc_found.contains(asked));
    // As it is while `inferAssoc` works on it: no answer, and none kept.
    const conf = for (ctx.conformances.items) |*c| {
        if (c.assoc.len == 1 and std.mem.eql(u8, c.assoc[0].name, "Item")) break c;
    } else return error.TestUnexpectedResult;
    const right = conf.*;
    ctx.assoc_found.clearRetainingCapacity();
    conf.assoc_state = .computing;
    conf.assoc = &.{};
    try std.testing.expectEqual(@as(?sema.TypeId, null), try sema.assocType(ctx, z, of, "Item"));
    try std.testing.expect(!ctx.assoc_found.contains(asked));
    conf.* = right;
    try std.testing.expectEqual(@as(?sema.TypeId, ctx.types.int_id), try sema.assocType(ctx, z, of, "Item"));
    // One found before what types hold is known is not read once it is.
    ctx.assoc_found.getPtr(asked).?.* = &.{.{ .name = "Item", .ty = ctx.types.bool_id, .api = of }};
    try std.testing.expectEqual(@as(?sema.TypeId, ctx.types.bool_id), try sema.assocType(ctx, z, of, "Item"));
    ctx.assoc_at.contents = false;
    try std.testing.expectEqual(@as(?sema.TypeId, ctx.types.int_id), try sema.assocType(ctx, z, of, "Item"));
}

test "a built-in type's method is judged alike however its call is spelled, for every method there is" {
    // `!c.set(v)`, `Cell[E].set(!c, v)`, `A.set(!c, v)` of an alias, and
    // `!@set(v)` in an addition, the one way an API reaches the method,
    // are one call. Each method of each type a program names with no
    // import, those built in and those std/prelude.rig writes, is called
    // each way on parameters, at several element types, and in a generic
    // body with an instance; all must be accepted, or all refused by the
    // same pass. So must a method of a type with no type parameter as a
    // function value; a task (`(!m).reserve(4)&`) may be refused for more.
    // The methods are read from the compiler's own tables, so one added
    // later is judged too.
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const Element = struct {
        /// The type's arguments, as each call writes them.
        key: []const u8,
        value: []const u8,
        /// A generic body's parameters, and the arguments of its instance.
        params: []const u8 = "",
        at: [2][]const u8 = .{ "", "" },
        /// A value of `value` is moved, not copied.
        moves: bool = false,
    };
    const decls = "type V = ?String\n\nobj W\n  v: ?String\n\n  drop(!@)\n    print(@v)\n";
    const elements = [_]Element{
        .{ .key = "V", .value = "V" },
        .{ .key = "Int", .value = "Int" },
        .{ .key = "Int", .value = "Int!" },
        .{ .key = "String", .value = "W", .moves = true },
        .{ .key = "K", .value = "E", .params = "[K: Copy + Hash, E: Copy + Hash]", .at = .{ "V", "V" } },
        .{ .key = "K", .value = "E", .params = "[K: Copy + Hash + Owned, E: Copy + Hash + Owned]", .at = .{ "Int", "Int" } },
        .{ .key = "K", .value = "E", .params = "[K: Hash, E]", .at = .{ "V", "W" }, .moves = true },
    };
    const Way = enum { value, type, alias, addition, function, task };
    const ways = std.enums.values(Way).len;
    // A call that is not written is "".
    const Pair = struct { name: []const u8, calls: [ways][]const u8, starts: [ways]usize = @splat(0), says: [ways][]const u8 = @splat("") };
    var differ = false;
    // Whether each method was once a call whose types fit.
    var judged: std.StringArrayHashMapUnmanaged(bool) = .empty;
    for (elements) |el| {
        var pairs: std.ArrayList(Pair) = .empty;
        {
            var graph = try checkedText("sub main()\n  m: Map[Int, Int] = Map()\n  print(m.len)\n");
            defer graph.deinit();
            try std.testing.expect(!graph.hasErrors());
            const root = graph.root().sema;
            const prelude = for (graph.modules.items) |m| {
                if (sema.isPrelude(m.sema)) break m.sema;
            } else return error.TestUnexpectedResult;
            for ([_]*sema.SemContext{ root, prelude }) |ctx| {
                const builtin = ctx == root;
                for (ctx.symbols.items[if (builtin) 1 else ctx.builtin_end..if (builtin) ctx.builtin_end else ctx.symbols.items.len]) |sym| {
                    if (sym.fields == null or !std.ascii.isUpper(sym.name[0]) or (sym.kind != .generic_type and sym.kind != .nominal_type)) continue;
                    const names = try a.alloc([]const u8, if (sym.type_params) |ps| ps.len else 0);
                    for (names, 0..) |*n, i| n.* = ctx.symbols.items[sym.type_params.?[i]].name;
                    // The body's parameters that a call of the method says.
                    const generic = if (el.params.len == 0 or names.len == 0) "" else if (names.len == 2) el.params else try a.print("[{s}", .{el.params[std.mem.find(u8, el.params, ", ").? + 2 ..]});
                    for (sym.fields.?) |f| {
                        if (!f.is_method or f.is_drop_method or f.self_mode == .none or (!builtin and !f.is_pub)) continue;
                        const fun = ctx.types.get(f.ty).function;
                        // Its parameters, and a generic body's instance's.
                        var params: [2]std.ArrayList(u8) = .{ .empty, .empty };
                        // The arguments it passes on, self's first.
                        var args: std.ArrayList(u8) = .empty;
                        var self_end: usize = 0;
                        var self_param: usize = 0;
                        for (fun.params, 0..) |ty, i| {
                            const text = try sema.formatType(ctx, ty);
                            const sep = if (i == 0) "" else ", ";
                            const written = try withArgs(a, text, names, el.key, el.value);
                            for (&params, [_][]const u8{ written, try withArgs(a, text, names, el.at[0], el.at[1]) }) |*d, t| try d.appendSlice(a, try a.print("{s}a{d}: {s}", .{ sep, i, t }));
                            const mark = switch (ctx.types.get(ty)) {
                                .write_view => "!",
                                .read_view => "?",
                                .shared => "<",
                                else => if ((i == 0 and f.self_mode == .value) or (el.moves and (std.mem.eql(u8, written, el.value) or std.mem.eql(u8, written, el.key)))) "<" else "",
                            };
                            try args.appendSlice(a, try a.print("{s}{s}a{d}", .{ sep, mark, i }));
                            if (i == 0) {
                                self_end = args.items.len;
                                self_param = params[0].items.len;
                            }
                        }
                        const self_ty = try withArgs(a, try sema.formatType(ctx, sema.unwrapViews(ctx, fun.params[0])), names, el.key, el.value);
                        const gives = try withArgs(a, try sema.formatType(ctx, fun.returns), names, el.key, el.value);
                        const fails = if (std.mem.endsWith(u8, gives, "!")) "!" else "";
                        const drops = if (fun.returns == ctx.types.void_id or std.mem.eql(u8, gives, "Void!")) "" else "_ = ";
                        const rest = args.items[@min(args.items.len, self_end + 2)..];
                        const name = try a.print("{s}.{s}", .{ sym.name, f.name });
                        const n = pairs.items.len;
                        _ = try judged.getOrPutValue(a, name, false);
                        const self = args.items[0..self_end];
                        const alias = try a.print("A{d}", .{n});
                        var pair: Pair = .{ .name = name, .calls = @splat("") };
                        for ([_][]const u8{ self, self_ty, alias }, pair.calls[0..3], "abc") |on, *call, way| {
                            // An alias takes no type parameter.
                            if (way == 'c' and (generic.len > 0 or std.mem.findScalar(u8, "*?!", self_ty[0]) != null)) continue;
                            const named = if (way == 'c') try a.print("type {s} = {s}\n\n", .{ alias, self_ty }) else "";
                            const passes = if (way == 'a') rest else args.items;
                            const body = try a.print("{s}sub f{d}{c}{s}({s}){s}\n  {s}{s}.{s}({s}){s}\n", .{ named, n, way, generic, params[0].items, fails, drops, on, f.name, passes, fails });
                            call.* = if (generic.len == 0) body else try a.print("{s}\nsub i{d}{c}({s}){s}\n  f{d}{c}({s}){s}\n", .{ body, n, way, params[1].items, fails, n, way, args.items, fails });
                        }
                        // An addition is generic, and names no handle.
                        if (generic.len > 0 and self_ty[0] != '*') {
                            const mark = if (self[0] == '!' or self[0] == '?') self[0..1] else "<";
                            const on = if (self[0] == '!') "!" else "";
                            const own = params[0].items[self_param..];
                            const sig = try a.print("sub m{d}({s}@{s}){s}", .{ n, mark, own, fails });
                            var held: std.ArrayList(u8) = .empty;
                            for (names) |of| {
                                const letter = try withArgs(a, of, names, el.key, el.value);
                                if (std.mem.eql(u8, try withArgs(a, own, &.{letter}, "", ""), own)) continue;
                                try held.appendSlice(a, try a.print("  type {s}\n", .{letter}));
                            }
                            const ty = self_ty[0..std.mem.findScalar(u8, self_ty, '[').?];
                            pair.calls[3] = try a.print("api P{d}\n{s}\n  {s}\n\nadd {s}{s}: P{d}\n  {s}\n    {s}{s}@{s}({s}){s}\n\nsub i{d}d({s}){s}\n  {s}.m{d}({s}){s}\n", .{ n, held.items, sig, ty, generic, n, sig, drops, on, f.name, rest, fails, n, params[1].items, fails, self, n, rest, fails });
                        }
                        for ([_][]const u8{
                            try a.print("g = {s}.{s}\n  {s}g({s}){s}", .{ self_ty, f.name, drops, args.items, fails }),
                            try a.print("t = ({s}).{s}({s})&\n  {s}>t{s}", .{ self, f.name, rest, drops, fails }),
                        }, pair.calls[4..], "ef") |lines, *call, way| {
                            const body = try a.print("sub f{d}{c}{s}({s}){s}\n  {s}\n", .{ n, way, generic, params[0].items, fails, lines });
                            call.* = if (generic.len == 0) body else try a.print("{s}\nsub i{d}{c}({s}){s}\n  f{d}{c}({s}){s}\n", .{ body, n, way, params[1].items, fails, n, way, args.items, fails });
                        }
                        try pairs.append(a, pair);
                    }
                }
            }
        }
        // Types first; then ownership, which runs on a program with no
        // type error, over the calls that have none.
        for ([_][]const u8{ "types", "ownership" }) |pass| {
            const checked = try a.dupe(Pair, pairs.items);
            var text: std.ArrayList(u8) = .empty;
            try text.appendSlice(a, decls);
            for (pairs.items) |*p| for (&p.starts, p.calls, p.says) |*at, call, says| {
                if (says.len > 0 or call.len == 0) continue;
                try text.append(a, '\n');
                at.* = text.items.len;
                try text.appendSlice(a, call);
            };
            try text.appendSlice(a, "\nsub main()\n  print(1)\n");
            var graph = try checkedText(text.items);
            defer graph.deinit();
            for (graph.root().sema.diagnostics.items) |d| {
                if (d.severity != .@"error") continue;
                var in: ?*[]const u8 = null;
                for (pairs.items, checked) |*p, was| for (&p.says, p.calls, p.starts, was.says) |*says, call, start, before| {
                    if (call.len > 0 and before.len == 0 and start <= d.pos) in = says;
                };
                const says = in orelse {
                    std.debug.print("{s}: {s}\n", .{ pass, d.message });
                    return error.TestUnexpectedResult;
                };
                says.* = try a.print("{s}{s}: {s}\n", .{ says.*, pass, d.message });
            }
        }
        for (pairs.items) |p| {
            // No program names `OrderedMap`, so none has a call to judge;
            // and a wait is written `>t`.
            const unnamed = std.mem.find(u8, p.says[0], "unbound type") != null;
            if (unnamed or !std.mem.startsWith(u8, p.says[0], "types") or std.mem.eql(u8, p.name, "Task.wait")) try judged.put(a, p.name, true);
            if (unnamed) continue;
            // The type's name is an argument's text too, whose own errors
            // are said again there: the pass that refuses is compared.
            const first = struct {
                fn first(says: []const u8) []const u8 {
                    return says[0..std.mem.findScalar(u8, says, ':') orelse 0];
                }
            }.first;
            for (p.calls, p.says, std.enums.values(Way)) |call, says, way| {
                const alike = switch (way) {
                    .value => continue,
                    .type, .alias, .addition => std.mem.eql(u8, first(p.says[0]), first(says)),
                    // A method with no declaration, or a generic type's,
                    // is no function value; and a task asks more.
                    .function => std.mem.find(u8, says, "must be called") != null or std.mem.eql(u8, first(p.says[0]), first(says)),
                    .task => says.len > 0 or p.says[0].len == 0,
                };
                if (call.len == 0 or alike) continue;
                differ = true;
                std.debug.print("{s}  says: {s}\n{s}  says: {s}\n", .{ p.calls[0], p.says[0], call, says });
            }
        }
    }
    for (judged.keys(), judged.values()) |name, once| if (!once) {
        differ = true;
        std.debug.print("no element type here fits a call of `{s}`\n", .{name});
    };
    try std.testing.expect(!differ);
}
