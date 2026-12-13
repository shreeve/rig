//! `std.file`: reading a whole file into a `String` the runtime's
//! allocator owns, so the leak checker and the sanitizer see it, writing
//! one, open files, and what is at a path. Every call that reaches the
//! file system is a fallible waiting point. A whole read of a regular
//! file, and a call that only looks at a path (`exists_at`, `stat_into`,
//! `realpath`, `read_link`, `dir_entries`), runs in the task making it: on a local
//! disk the system call takes less than a trip to the pool and back.
//! Every other call runs on the blocking pool (`pool`), so only the task
//! making it waits: a read of anything but a regular file, and every
//! open of a File, write, rename, mkdir, and removal. A call that may
//! wait on another process (an open or a read of a FIFO, a write to a
//! full pipe) makes its own system calls, whose retry after a signal
//! (EINTR) stops when the task does (`rig.checkStop`); Zig's retry
//! inside std.Io would not.

const std = @import("std");
const builtin = @import("builtin");
const rig = @import("../runtime.zig");
const posix = std.posix;
const sys = posix.system;

/// `std.file.Error`, which the emitter names
/// `error.@"std.file.Error.name"`: the runtime's, which its reads and
/// writes of files fail with too.
pub const FileError = rig.net.FileError;
pub const Error = rig.Stop || FileError;

const not_found = error.@"std.file.Error.not_found";

/// Run `f` on the blocking pool as a fallible waiting point: a cancel of
/// the task, or its deadline, ends the wait with a `task.Error` while `f`
/// runs on to its end, or to its next retry of a system call a signal
/// ended (`rig.checkStop`), and its result is dropped (`rig.blockingStop`).
/// So `args` hold nothing the task may free meanwhile: paths and bytes,
/// which the pool copies, and plain values; a result that owns something
/// (a String, a descriptor, `Fd`) is freed by its drop.
fn pool(comptime T: type, comptime f: anytype, args: anytype) Error!T {
    return try (try rig.blockingStop(f, args, null));
}

/// A descriptor a pool call opened, closed when dropped, as a call whose
/// task stopped waiting drops its result.
const Fd = rig.net.Fd;

/// The FileError for a failure of Zig's, or the FileError itself. Zig
/// names each errno it expects; one it does not is `Unexpected`.
fn failure(err: anyerror) FileError {
    if (std.mem.startsWith(u8, @errorName(err), "std.file.Error.")) return @errorCast(err);
    return switch (err) {
        error.FileNotFound => not_found,
        error.PathAlreadyExists => error.@"std.file.Error.already_exists",
        error.AccessDenied => error.@"std.file.Error.denied",
        error.PermissionDenied => error.@"std.file.Error.not_permitted",
        error.ReadOnlyFileSystem => error.@"std.file.Error.read_only",
        error.NotDir => error.@"std.file.Error.not_directory",
        error.IsDir => error.@"std.file.Error.is_directory",
        error.DirNotEmpty => error.@"std.file.Error.not_empty",
        error.SymLinkLoop => error.@"std.file.Error.link_loop",
        error.NameTooLong => error.@"std.file.Error.name_too_long",
        error.DeviceBusy => error.@"std.file.Error.busy",
        error.CrossDevice => error.@"std.file.Error.cross_device",
        error.NoSpaceLeft => error.@"std.file.Error.no_space",
        error.BadPathName, error.InvalidArgument, error.NotLink => error.@"std.file.Error.invalid",
        error.NotOpenForReading, error.NotOpenForWriting => error.@"std.file.Error.bad_descriptor",
        error.BrokenPipe => error.@"std.file.Error.broken_pipe",
        error.InputOutput => error.@"std.file.Error.io",
        else => error.@"std.file.Error.failed",
    };
}

/// The FileError for a failed system call's `errno`.
fn errnoFailure(e: posix.E) FileError {
    return rig.net.fileFailure(e);
}

/// Nothing for a failure that means nothing is at the path: nothing at
/// it, or a file on the way to it, which some systems report as one and
/// some as the other. The error for any other failure; a `task.Error` as
/// it is.
fn absent(err: anyerror) Error!void {
    if (std.mem.startsWith(u8, @errorName(err), "std.task.Error.")) return @errorCast(err);
    const e = failure(err);
    if (e == not_found or e == error.@"std.file.Error.not_directory") return;
    return e;
}

// -----------------------------------------------------------------------------
// Whole files
// -----------------------------------------------------------------------------

/// The file at `path` in a String whose buffer holds exactly its bytes,
/// or null when nothing is there. A regular file is read up to the size
/// it has when opened, with no last read to find its end: bytes another
/// writer adds meanwhile are left out, as if they came after. One that
/// reports no size (a pipe, a device, a Linux `/proc` file) is read to
/// its end and the buffer trimmed.
///
/// A regular file is read in the task (`readInline`); a FIFO on Linux
/// on the pool from the descriptor the task opened (`readFifo`); anything
/// else, a device, a FIFO elsewhere, or a failure to report, on the pool
/// from the path (`readHere`), a FIFO among them read as `fifoBytes`
/// reads.
fn read_impl(path: []const u8) Error!?rig.String {
    return switch (try readInline(path)) {
        .got => |s| s,
        .fifo => |fd| pool(?rig.String, readFifo, .{Fd{ .fd = fd }}),
        .pool => pool(?rig.String, readHere, .{path}),
    };
}

/// What `readInline` did: read the file, or found nothing at the path;
/// opened a FIFO, whose descriptor the pool reads; or left the read to
/// the pool.
const Inline = union(enum) { got: ?rig.String, fifo: i32, pool };

/// `read` in the task, for a regular file. The open takes O_NONBLOCK,
/// so it never waits, and the descriptor's own stat decides, so only
/// what was opened as a regular file is read here. A FIFO is opened
/// too, which lets a writer waiting for its reader go on, so its
/// descriptor goes to the pool (`readFifo`), which reads what that
/// writer writes; except on macOS, where the path is looked at first,
/// so that nothing but a regular file is opened here, since its poll of
/// a FIFO never reports the writers gone. Nothing at the path is null, as
/// on the pool; any other failure, and a read that would wait (a
/// regular file a lock holds), is left to the pool, which reports or
/// waits as it would.
fn readInline(path: []const u8) Error!Inline {
    try rig.checkStop();
    var buf: Path = .{};
    defer buf.free();
    const z = buf.of(path) catch |err| {
        try absent(err);
        return .{ .got = null };
    };
    const io = rig.io();
    if (comptime !fifo_by_descriptor) {
        const named = statAt(cwd, z, true) catch |e| {
            if (e == not_found or e == error.@"std.file.Error.not_directory") return .{ .got = null };
            return .pool;
        };
        if (named.kind != .file) return .pool;
    }
    const fd = openAt(z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NONBLOCK = true }) catch |err| {
        if (std.mem.startsWith(u8, @errorName(err), "std.task.Error.")) return err;
        const e = failure(err);
        if (e == not_found or e == error.@"std.file.Error.not_directory") return .{ .got = null };
        return .pool;
    };
    var kept = false;
    defer if (!kept) {
        _ = sys.close(fd);
    };
    const file: std.Io.File = .{ .handle = fd, .flags = .{ .nonblocking = true } };
    const st = file.stat(io) catch return .pool;
    if (fifo_by_descriptor and st.kind == .named_pipe) {
        kept = true;
        return .{ .fifo = fd };
    }
    if (st.kind != .file) return .pool;
    const s = readOpen(fd, st) catch |err| switch (err) {
        error.WouldBlock => return .pool,
        else => |e| return e,
    };
    return .{ .got = s };
}

/// Whether `readInline` opens a FIFO and hands its descriptor to the
/// pool (`readFifo`): on Linux, whose poll of a FIFO waits for a writer
/// when none has come since the open, and reports POLLHUP once the
/// writers are gone. macOS's reports nothing either way, so a read of
/// nothing there could not tell the end from a writer yet to come.
const fifo_by_descriptor = builtin.os.tag == .linux;

/// The bytes of the FIFO `readInline` opened, nonblocking, at `fd`
/// (`fifoBytes`).
fn readFifo(fd: Fd) Error!?rig.String {
    var own = fd;
    defer own.__rig_drop();
    return try fifoBytes(own.fd, false);
}

/// The bytes of the FIFO open at `fd`, which does not block, as a
/// blocking read gives them: up to the end its last writer leaves.
/// Opened once a writer came (`paired`), a read of nothing (0) is that
/// end. Opened without waiting, as `readInline` opens, it is the end
/// once a poll has reported the writers gone (POLLHUP), and otherwise
/// means no writer has come yet, or one left between the poll and the
/// read: the next poll waits for a writer or reports the one that left.
/// Each read takes what the FIFO holds, up to a full pipe's 64 KiB; each
/// wait is a `rig.net.FifoWait`'s, bounded on macOS, whose poll never
/// reports the end.
fn fifoBytes(fd: i32, paired: bool) Error!rig.String {
    var s: rig.String = .empty;
    errdefer rig.dropElement(rig.String, &s);
    var w: rig.net.FifoWait = .{};
    var gone = false;
    while (true) {
        const n = readSome(fd, s.roomFor(64 * 1024)) catch |err| switch (err) {
            error.WouldBlock => {
                gone = try w.wait(fd);
                continue;
            },
            else => |e| return e,
        };
        if (n > 0) {
            s.list.items.len += n;
            continue;
        }
        if (paired or gone) break;
        gone = try w.wait(fd);
    }
    s.fit();
    return s;
}

fn readHere(path: []const u8) Error!?rig.String {
    var buf: Path = .{};
    defer buf.free();
    const z = buf.of(path) catch |err| {
        try absent(err);
        return null;
    };
    // Opened as a directory may be, so that one stat gives both what it is
    // and its size. A FIFO's open waits for a writer; then its reads do
    // not block (`fifoBytes`).
    const fd = openAt(z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }) catch |err| {
        try absent(err);
        return null;
    };
    defer _ = sys.close(fd);
    const file: std.Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    const st = file.stat(rig.io()) catch |err| return failure(err);
    if (st.kind == .directory) return error.@"std.file.Error.is_directory";
    if (st.kind == .named_pipe) {
        try setNonblocking(fd, true);
        return try fifoBytes(fd, true);
    }
    return readOpen(fd, st) catch |err| switch (err) {
        error.WouldBlock => error.@"std.file.Error.failed",
        else => |e| e,
    };
}

/// The bytes of the file open at `fd`, whose stat is `st`, as `read`
/// gives them; `WouldBlock` when `fd` is nonblocking and a read would
/// wait.
fn readOpen(fd: i32, st: std.Io.File.Stat) (Error || error{WouldBlock})!rig.String {
    const size = std.math.cast(usize, st.size) orelse rig.oom();
    const sized = st.kind == .file and size > 0;
    var s: rig.String = .empty;
    errdefer rig.dropElement(rig.String, &s);
    _ = s.roomFor(size);
    // A sized file is read into the spare capacity up to its size (the
    // buffer may hold more), and is done once that is read.
    if (sized) {
        while (s.list.items.len < size) {
            const room = s.list.unusedCapacitySlice();
            const n = try readSome(fd, room[0..@min(room.len, size - s.list.items.len)]);
            if (n == 0) break;
            s.list.items.len += n;
        }
    } else try readRest(fd, &s);
    s.fit();
    return s;
}

/// The rest of a file that reports no size onto `s`: into its spare
/// capacity, then, once that is full, into `probe`, which finds the end
/// without growing the buffer. Only such a read has `probe` on its
/// stack, which Zig's safe builds fill at every call.
fn readRest(fd: i32, s: *rig.String) (Error || error{WouldBlock})!void {
    var probe: [4096]u8 = undefined;
    while (true) {
        const room = s.list.unusedCapacitySlice();
        const into = if (room.len > 0) room else &probe;
        const n = try readSome(fd, into);
        if (n == 0) return;
        if (room.len > 0) s.list.items.len += n else s.appendBytes(probe[0..n]);
    }
}

/// Write `data` as the whole file at `path`, creating it or emptying it
/// first, or at its end (`at_end`), and making each missing directory
/// on the way to it when `parents`.
fn write_file_impl(path: []const u8, data: []const u8, at_end: bool, parents: bool) Error!void {
    return pool(void, writeHere, .{ path, data, at_end, parents });
}

fn writeHere(path: []const u8, data: []const u8, at_end: bool, parents: bool) Error!void {
    const fd = try openMaking(path, if (at_end) .append else .truncate, parents);
    defer _ = sys.close(fd);
    try writeAll(fd, data);
}

/// Move what is at `from` to `to`.
fn rename_impl(from: []const u8, to: []const u8) Error!void {
    return pool(void, renameHere, .{ from, to });
}

/// A system call of its own, so each errno is the system's reason: Zig's
/// `Dir.rename` takes EINVAL (a directory moved into itself) for its
/// caller's bug and panics.
fn renameHere(from: []const u8, to: []const u8) Error!void {
    var from_buf: Path = .{};
    defer from_buf.free();
    var to_buf: Path = .{};
    defer to_buf.free();
    const a = try from_buf.of(from);
    const b = try to_buf.of(to);
    while (true) {
        switch (posix.errno(sys.renameat(posix.AT.FDCWD, a, posix.AT.FDCWD, b))) {
            .SUCCESS => return,
            .INTR => try rig.checkStop(),
            else => |e| return errnoFailure(e),
        }
    }
}

/// Make the directory `path`, and each missing one on the way to it when
/// `parents`. A directory there already is fine.
fn make_dir_impl(path: []const u8, parents: bool) Error!void {
    return pool(void, mkdirHere, .{ path, parents });
}

fn mkdirHere(path: []const u8, parents: bool) FileError!void {
    if (!parents) {
        std.Io.Dir.cwd().createDir(rig.io(), path, .default_dir) catch |err| return switch (failure(err)) {
            error.@"std.file.Error.already_exists" => if (isFile(path)) error.@"std.file.Error.already_exists" else {},
            else => |e| e,
        };
        return;
    }
    std.Io.Dir.cwd().createDirPath(rig.io(), path) catch |err| return switch (failure(err)) {
        // A file where a directory is wanted is something there already.
        error.@"std.file.Error.not_directory" => if (isFile(path)) error.@"std.file.Error.already_exists" else error.@"std.file.Error.not_directory",
        else => |e| e,
    };
}

/// Whether anything is at `path`, links followed: a link that names
/// nothing is not. Any failure but "nothing there" is an error. In the
/// task, as each call that only looks at a path is: none opens what is
/// there, so none waits on another process.
fn exists_at_impl(path: []const u8) Error!bool {
    try rig.checkStop();
    return existsHere(path);
}

fn existsHere(path: []const u8) Error!bool {
    _ = statPath(path, true) catch |err| {
        try absent(err);
        return false;
    };
    return true;
}

/// Whether a file, or anything but a directory, is at `path`.
fn isFile(path: []const u8) bool {
    const s = statPath(path, true) catch return false;
    return s.kind != .directory;
}

/// Remove the file or empty directory at `path`, whichever is there, as
/// C's `remove(3)` does: false when nothing was there.
fn remove_impl(path: []const u8) Error!bool {
    return pool(bool, removeHere, .{path});
}

fn removeHere(path: []const u8) Error!bool {
    var buf: Path = .{};
    defer buf.free();
    const z = try buf.of(path);
    return unlinkAt(z) catch |unlinked| {
        if (unlinked == error.@"std.task.Error.canceled" or unlinked == error.@"std.task.Error.timeout") return unlinked;
        // A directory, which `unlink` will not remove (EISDIR on Linux,
        // EPERM on macOS), or `unlink`'s own failure, which a path that
        // is no directory makes the one to report.
        return rmdirAt(z) catch |removed|
            if (removed == error.@"std.file.Error.not_directory") unlinked else removed;
    };
}

/// Remove what is at `path` but a directory, a symbolic link itself and
/// not what it names: false when nothing was there. A directory fails
/// with the system's reason: EISDIR on Linux, EPERM on macOS.
fn unlink_impl(path: []const u8) Error!bool {
    return pool(bool, unlinkHere, .{path});
}

fn unlinkHere(path: []const u8) Error!bool {
    var buf: Path = .{};
    defer buf.free();
    return unlinkAt(try buf.of(path));
}

fn unlinkAt(z: [*:0]const u8) Error!bool {
    while (true) switch (posix.errno(sys.unlink(z))) {
        .SUCCESS => return true,
        .NOENT => return false,
        .INTR => try rig.checkStop(),
        else => |e| return errnoFailure(e),
    };
}

/// Remove the empty directory at `path`: false when nothing was there.
/// A file, or a file on the way, fails with ENOTDIR.
fn rmdir_impl(path: []const u8) Error!bool {
    return pool(bool, rmdirHere, .{path});
}

fn rmdirHere(path: []const u8) Error!bool {
    var buf: Path = .{};
    defer buf.free();
    return rmdirAt(try buf.of(path));
}

fn rmdirAt(z: [*:0]const u8) Error!bool {
    while (true) switch (posix.errno(sys.rmdir(z))) {
        .SUCCESS => return true,
        .NOENT => return false,
        .INTR => try rig.checkStop(),
        else => |e| return errnoFailure(e),
    };
}

/// The absolute path `path` names, links resolved, or null when nothing
/// is there. In the task: resolving a path reads links, and opens
/// nothing that waits (Zig's own, without libc, opens with O_PATH and
/// O_NONBLOCK).
fn realpath_impl(path: []const u8) Error!?rig.String {
    try rig.checkStop();
    return realpathHere(path);
}

/// Written straight into the String's room for the longest path, which
/// `fit` then cuts to the path's length: a buffer of that length on the
/// stack would be filled at every call in Zig's safe builds.
fn realpathHere(path: []const u8) Error!?rig.String {
    var s: rig.String = .empty;
    const room = s.roomFor(std.Io.Dir.max_path_bytes);
    const n = std.Io.Dir.cwd().realPathFile(rig.io(), path, room) catch |err| {
        rig.dropElement(rig.String, &s);
        try absent(err);
        return null;
    };
    s.list.items.len = n;
    s.fit();
    return s;
}

/// What the symbolic link at `path` holds, the path it names as written
/// there, or null when nothing is at `path`; a path that is not a link
/// fails with `file.Error.invalid` (EINVAL), as readlink(2) does, and so
/// does a path with a 0 byte in it. In the task, written straight into
/// the String's room for the longest path, as `realpathHere` is.
fn read_link_impl(path: []const u8) Error!?rig.String {
    try rig.checkStop();
    if (std.mem.findScalar(u8, path, 0) != null) return error.@"std.file.Error.invalid";
    var s: rig.String = .empty;
    const room = s.roomFor(std.Io.Dir.max_path_bytes);
    const n = std.Io.Dir.cwd().readLink(rig.io(), path, room) catch |err| {
        rig.dropElement(rig.String, &s);
        try absent(err);
        return null;
    };
    s.list.items.len = n;
    s.fit();
    return s;
}

// -----------------------------------------------------------------------------
// What is at a path
// -----------------------------------------------------------------------------

/// `stat`'s answer onto `info` (std/file.rig), or false when nothing is
/// at `path`. In the task.
fn stat_into_impl(path: []const u8, info: *rig.List(i64)) Error!bool {
    try rig.checkStop();
    const got = (try statHere(path)) orelse return false;
    for (got) |n| info.push(n);
    return true;
}

fn statHere(path: []const u8) Error!?[4]i64 {
    var buf: Path = .{};
    defer buf.free();
    const z = buf.of(path) catch |err| {
        try absent(err);
        return null;
    };
    const here = statAt(cwd, z, false) catch |err| {
        try absent(err);
        return null;
    };
    var s = here;
    if (here.kind == .sym_link) {
        s = statAt(cwd, z, true) catch |err| blk: {
            // A link that names nothing.
            try absent(err);
            var broken = here;
            broken.kind = .unknown;
            broken.size = 0;
            break :blk broken;
        };
    }
    return .{
        kindCode(s.kind),
        @intFromBool(here.kind == .sym_link),
        @intCast(@min(s.size, std.math.maxInt(i64))),
        @intCast(std.math.clamp(s.mtime.nanoseconds, std.math.minInt(i64), std.math.maxInt(i64))),
    };
}

fn kindCode(kind: std.Io.File.Kind) i64 {
    return switch (kind) {
        .file => 0,
        .directory => 1,
        else => 2,
    };
}

/// The entries of the directory at `path`, last name first, onto `names`,
/// and each one's kind, plus 4 for a link, onto `codes`; false when
/// nothing is at `path`. In the task: the directory is opened with
/// O_DIRECTORY, which fails on anything else without opening it.
fn dir_entries_impl(path: []const u8, names: *rig.List(rig.String), codes: *rig.List(i64)) Error!bool {
    try rig.checkStop();
    var got = (try entriesHere(path)) orelse return false;
    std.mem.swap(rig.List(rig.String), names, &got.names);
    std.mem.swap(rig.List(i64), codes, &got.codes);
    rig.dropElement(Entries, &got);
    return true;
}

/// A directory's entries as `dir_entries` gives them, dropped whole when
/// reading them fails.
const Entries = struct {
    names: rig.List(rig.String) = .empty,
    codes: rig.List(i64) = .empty,
};

fn entriesHere(path: []const u8) Error!?Entries {
    const io = rig.io();
    var dir: std.Io.Dir = .{ .handle = (try openDirAt(path)) orelse return null };
    defer dir.close(io);
    var out: Entries = .{};
    errdefer rig.dropElement(Entries, &out);
    // Many entries to a system call, where `iterate`'s 2 KiB holds about
    // 55; and no seek to the start of a directory just opened. From the
    // runtime's allocator, which writes nothing over it: on the stack,
    // Zig's safe builds would fill all 32 KiB at every call.
    const buf = rig.allocSlice(usize, dir_buffer_bytes / @sizeOf(usize));
    defer rig.freeSlice(usize, buf);
    var reader: std.Io.Dir.Reader = .init(dir, std.mem.sliceAsBytes(buf));
    reader.state = .reading;
    while (reader.next(io) catch |err| return failure(err)) |entry| {
        var kind = entry.kind;
        var link = kind == .sym_link;
        // A link's kind is what it names; a kind the directory does not
        // record is looked up.
        if (kind == .unknown or link) {
            var name: Path = .{};
            defer name.free();
            if (name.of(entry.name)) |z| {
                if (kind == .unknown) {
                    if (statAt(dir.handle, z, false)) |here| {
                        link = here.kind == .sym_link;
                        kind = here.kind;
                    } else |_| {}
                }
                if (link) kind = if (statAt(dir.handle, z, true)) |target| target.kind else |_| .unknown;
            } else |_| if (link) {
                kind = .unknown;
            }
        }
        out.names.push(fresh(entry.name));
        out.codes.push(kindCode(kind) + @as(i64, if (link) 4 else 0));
    }
    // Sorted in place, the two lists together.
    const Later = struct {
        names: []rig.String,
        codes: []i64,
        pub fn lessThan(s: @This(), a: usize, b: usize) bool {
            return std.mem.order(u8, s.names[a].list.items, s.names[b].list.items) == .gt;
        }
        pub fn swap(s: @This(), a: usize, b: usize) void {
            std.mem.swap(rig.String, &s.names[a], &s.names[b]);
            std.mem.swap(i64, &s.codes[a], &s.codes[b]);
        }
    };
    const later: Later = .{ .names = out.names.items(), .codes = out.codes.items() };
    // A short list as `pdqContext` sorts one, but without the stack of
    // ranges it makes first, which Zig's safe builds fill at every call:
    // names in a directory differ, so the order is the same.
    if (out.names.len <= 24) std.sort.insertionContext(0, out.names.len, later) else std.sort.pdqContext(0, out.names.len, later);
    return out;
}

/// The bytes of the buffer `entriesHere` reads a directory into.
const dir_buffer_bytes = 32 << 10;

/// A descriptor of the directory at `path`, open to read its entries, or
/// null when nothing is at `path`; anything else there, or on the way
/// to it, is `not_directory`. The open of Zig's `Dir.openDir`, with the
/// FileErrors its errors give, but with the path copied as `Path`
/// copies it.
fn openDirAt(path: []const u8) Error!?posix.fd_t {
    var buf: Path = .{};
    defer buf.free();
    const z = buf.of(path) catch |err| {
        if (err == not_found) return null;
        return err;
    };
    while (true) {
        const rc = sys.openat(cwd, z, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, @as(posix.mode_t, 0));
        switch (posix.errno(rc)) {
            .SUCCESS => return @intCast(rc),
            .INTR => try rig.checkStop(),
            .NOENT => return null,
            else => |e| return pathFailure(e),
        }
    }
}

// -----------------------------------------------------------------------------
// Open files
// -----------------------------------------------------------------------------

/// A descriptor of the file at `path` open to read, or null when nothing
/// is there. Without `wait`, the open does not wait for a FIFO's writer
/// or a device to be ready: it opens with O_NONBLOCK, then clears it, so
/// the reads after it wait as any read does. On macOS a FIFO's is left
/// not blocking, either way, and its reads wait in `poll`
/// (`rig.net.FifoWait`): a read parked in the kernel there can miss the
/// end its writers leave.
fn open_fd_impl(path: []const u8, wait: bool) Error!?i64 {
    const got = (try pool(?Fd, openHere, .{ path, wait })) orelse return null;
    return got.fd;
}

fn openHere(path: []const u8, wait: bool) Error!?Fd {
    var buf: Path = .{};
    defer buf.free();
    const fd = openAt(try buf.of(path), .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NONBLOCK = !wait }) catch |err| {
        try absent(err);
        return null;
    };
    var got: Fd = .{ .fd = fd };
    errdefer got.__rig_drop();
    const fifo = darwin and (try statFd(fd)).kind == .named_pipe;
    if (fifo) try setNonblocking(fd, true) else if (!wait) try setNonblocking(fd, false);
    return got;
}

/// Whether a FIFO's descriptor is left not blocking (`open_fd`).
const darwin = builtin.os.tag.isDarwin();

/// What is open at `fd`.
fn statFd(fd: i32) FileError!std.Io.File.Stat {
    const file: std.Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    return file.stat(rig.io()) catch |err| failure(err);
}

/// Set or clear O_NONBLOCK on `fd`: cleared, its reads wait.
fn setNonblocking(fd: i32, on: bool) FileError!void {
    const flags = try fcntl(fd, posix.F.GETFL, 0);
    const nonblock: usize = @as(u32, @bitCast(posix.O{ .NONBLOCK = true }));
    _ = try fcntl(fd, posix.F.SETFL, if (on) flags | nonblock else flags & ~nonblock);
}

fn fcntl(fd: i32, cmd: i32, arg: usize) FileError!usize {
    while (true) {
        const rc = sys.fcntl(fd, cmd, arg);
        switch (posix.errno(rc)) {
            .SUCCESS => return @intCast(rc),
            .INTR => {},
            else => |e| return errnoFailure(e),
        }
    }
}

/// A descriptor of the file at `path`, created or emptied, open to
/// write, each missing directory on the way to it made when `parents`.
fn create_fd_impl(path: []const u8, parents: bool) Error!i64 {
    return (try pool(Fd, createHere, .{ path, parents })).fd;
}

fn createHere(path: []const u8, parents: bool) Error!Fd {
    return .{ .fd = try openMaking(path, .truncate, parents) };
}

/// Open `path` to write, creating it when it is not there, and each
/// missing directory on the way to it when `parents`: emptied, or to
/// write at its end.
fn openMaking(path: []const u8, how: enum { truncate, append }, parents: bool) Error!i32 {
    var buf: Path = .{};
    defer buf.free();
    const z = try buf.of(path);
    var flags: posix.O = .{ .ACCMODE = .WRONLY, .CREAT = true, .CLOEXEC = true };
    if (how == .truncate) flags.TRUNC = true else flags.APPEND = true;
    return openAt(z, flags) catch |err| {
        if (err != not_found or !parents) return err;
        // A directory on the way is missing: make them all, then try once
        // more.
        const parent = std.fs.path.dirname(path) orelse return err;
        std.Io.Dir.cwd().createDirPath(rig.io(), parent) catch |e| return failure(e);
        return openAt(z, flags);
    };
}

/// Open `path`, which may wait: a FIFO's open waits for its other end.
fn openAt(path: [*:0]const u8, flags: posix.O) Error!i32 {
    try rig.checkStop();
    while (true) {
        const rc = sys.openat(posix.AT.FDCWD, path, flags, @as(posix.mode_t, 0o666));
        switch (posix.errno(rc)) {
            .SUCCESS => return @intCast(rc),
            .INTR => try rig.checkStop(),
            else => |e| return errnoFailure(e),
        }
    }
}

/// A path with a 0 after it, as a system call takes it, kept for one
/// call: on the stack when shorter than `short`, as nearly every path
/// is, and otherwise in a block from the runtime's allocator, which
/// `free` gives back. Zig's safe builds fill every `undefined` local at
/// each call, so a buffer for the longest path (4 KiB on Linux) on the
/// stack would cost every call that fill.
const Path = struct {
    short: [512]u8 = undefined,
    long: []u8 = &.{},

    /// `path` with a 0 after it. A path as long as the longest the
    /// system takes is `name_too_long`, one with a 0 in it `invalid`,
    /// and the empty path `not_found`, as the system reports it.
    fn of(p: *Path, path: []const u8) FileError![*:0]const u8 {
        if (path.len >= std.Io.Dir.max_path_bytes) return error.@"std.file.Error.name_too_long";
        if (std.mem.findScalar(u8, path, 0) != null) return error.@"std.file.Error.invalid";
        if (path.len == 0) return not_found;
        const into: []u8 = if (path.len < p.short.len) &p.short else long: {
            p.long = rig.allocSlice(u8, path.len + 1);
            break :long p.long;
        };
        @memcpy(into[0..path.len], path);
        into[path.len] = 0;
        return into[0..path.len :0];
    }

    fn free(p: *Path) void {
        rig.freeSlice(u8, p.long);
        p.long = &.{};
    }
};

/// The working directory, for the `*at` system calls.
const cwd = posix.AT.FDCWD;

/// What is at `path`, a link followed when `follow`: `statAt` in the
/// working directory.
fn statPath(path: []const u8, follow: bool) FileError!std.Io.File.Stat {
    var buf: Path = .{};
    defer buf.free();
    return statAt(cwd, try buf.of(path), follow);
}

/// What is at `z` in the directory open at `dir`, a link followed when
/// `follow`: what Zig's `Dir.statFile` gives, from the same system call
/// (statx on Linux, fstatat elsewhere), but from a path already ended by
/// a 0: `statFile` copies each path into a buffer for the longest one,
/// which Zig's safe builds fill at every call.
fn statAt(dir: posix.fd_t, z: [*:0]const u8, follow: bool) FileError!std.Io.File.Stat {
    while (true) {
        if (comptime builtin.os.tag == .linux) {
            const linux = std.os.linux;
            const flags: u32 = linux.AT.NO_AUTOMOUNT | @as(u32, if (follow) 0 else linux.AT.SYMLINK_NOFOLLOW);
            var stx = std.mem.zeroes(linux.Statx);
            switch (linux.errno(linux.statx(dir, z, flags, std.Io.Threaded.linux_statx_request, &stx))) {
                .SUCCESS => return std.Io.Threaded.statFromLinux(&stx) catch error.@"std.file.Error.failed",
                .INTR => continue,
                else => |e| return pathFailure(e),
            }
        } else {
            var st = std.mem.zeroes(posix.Stat);
            const flags: u32 = if (follow) 0 else posix.AT.SYMLINK_NOFOLLOW;
            switch (posix.errno(sys.fstatat(dir, z, &st, flags))) {
                .SUCCESS => return std.Io.Threaded.statFromPosix(&st),
                .INTR => continue,
                else => |e| return pathFailure(e),
            }
        }
    }
}

/// The FileError of a failed open of a directory (`openDirAt`) or stat
/// (`statAt`): what `failure` gives for the error Zig's `openDir` and
/// `statFile` make of the `errno`. Where Zig's takes an `errno` for a
/// bug of its own (Linux's ENAMETOOLONG from statx, a name in the path
/// longer than the system takes), it is the system's reason.
fn pathFailure(e: posix.E) FileError {
    return switch (e) {
        .ACCES, .PERM, .LOOP, .NOENT, .NOTDIR, .NAMETOOLONG, .INVAL => errnoFailure(e),
        .ILSEQ => error.@"std.file.Error.invalid",
        else => error.@"std.file.Error.failed",
    };
}

/// `File.read`: up to `max` bytes onto the end of `into`, read into its
/// own buffer (`rig.net.fileReadInto`).
fn read_from_impl(fd: i64, into: *rig.String, max: i64) Error!i64 {
    return @intCast(try rig.net.fileReadInto(fd, into, @intCast(@max(max, 0))));
}

/// `File.write`: on the blocking pool, or for a standard stream through
/// `print`'s buffer (`rig.net.fileWrite`).
pub fn write_to(fd: i64, bytes: []const u8, out: rig.ErrSlot) Error!void {
    return rig.net.fileWrite(fd, bytes) catch |e| {
        var buf: [rig.net.path_max]u8 = undefined;
        return rig.failText(out, e, rig.net.fdPath(fd, &buf));
    };
}

/// `File.flush`: what `print` buffered, written out, for stdout.
pub fn flush_fd(fd: i64, out: rig.ErrSlot) Error!void {
    return rig.net.fileFlush(fd) catch |e| {
        var buf: [rig.net.path_max]u8 = undefined;
        return rig.failText(out, e, rig.net.fdPath(fd, &buf));
    };
}

/// `File.sync`, `sync_data`, and `sync_fs` (`how` 0, 1, 2): the file
/// written out to its device, on the blocking pool (`rig.net.fileSync`).
fn sync_fd_impl(fd: i64, how: i64) Error!void {
    return rig.net.fileSync(fd, @enumFromInt(how));
}

/// `File.is_terminal`: isatty, on the task's own thread, as a standard
/// stream's write runs. A descriptor that is not open is no terminal.
pub fn terminal_fd(fd: i64) bool {
    const f: std.Io.File = .{ .handle = @intCast(fd), .flags = .{ .nonblocking = false } };
    return f.isTty(rig.io()) catch false;
}

/// Read what comes into `into`, once any does: how many bytes, 0 at the
/// end of the file; `WouldBlock` when `fd` is nonblocking and nothing
/// has come.
fn readSome(fd: i32, into: []u8) (Error || error{WouldBlock})!usize {
    try rig.checkStop();
    while (true) {
        const rc = sys.read(fd, into.ptr, into.len);
        switch (posix.errno(rc)) {
            .SUCCESS => return @intCast(rc),
            .INTR => try rig.checkStop(),
            .AGAIN => return error.WouldBlock,
            else => |e| return errnoFailure(e),
        }
    }
}

fn writeAll(fd: i32, bytes: []const u8) Error!void {
    try rig.checkStop();
    var at: usize = 0;
    while (at < bytes.len) {
        const rc = sys.write(fd, bytes[at..].ptr, bytes.len - at);
        switch (posix.errno(rc)) {
            .SUCCESS => at += @intCast(rc),
            .INTR => try rig.checkStop(),
            else => |e| return errnoFailure(e),
        }
    }
}

/// Close `fd`, unless it is a standard stream's, which stays open for
/// `print`, `warn`, and the next `io.stdin()`.
pub fn close(fd: i64) void {
    if (fd <= 2) return;
    _ = sys.close(@intCast(fd));
}

/// `reason`'s words for the member at `member` in `file.Error`'s order:
/// what `strerror` gives for its errno, on macOS or with glibc.
pub fn reason_text(member: i64) []const u8 {
    const apple = builtin.os.tag.isDarwin();
    const words = [_][]const u8{
        "No such file or directory",
        "File exists",
        "Permission denied",
        "Operation not permitted",
        "Read-only file system",
        "Not a directory",
        "Is a directory",
        "Directory not empty",
        "Too many levels of symbolic links",
        "File name too long",
        if (apple) "Resource busy" else "Device or resource busy",
        if (apple) "Cross-device link" else "Invalid cross-device link",
        "No space left on device",
        "Invalid argument",
        "Bad file descriptor",
        "Broken pipe",
        "Input/output error",
        "Unknown error",
    };
    return words[@intCast(member)];
}

/// A fresh String of `bytes`.
fn fresh(bytes: []const u8) rig.String {
    return .ofBytes(bytes);
}

// The calls std/file.rig binds: each fails with the path it was given,
// or the path of the file it was given (`rig.net.fdPath`), as the fields of its
// `file.Error` member (`rig.failText`), made only as it fails.

pub fn read(path: []const u8, out: rig.ErrSlot) Error!?rig.String {
    return read_impl(path) catch |e| rig.failText(out, e, path);
}

pub fn write_file(path: []const u8, data: []const u8, at_end: bool, parents: bool, out: rig.ErrSlot) Error!void {
    return write_file_impl(path, data, at_end, parents) catch |e| rig.failText(out, e, path);
}

pub fn rename(from: []const u8, to: []const u8, out: rig.ErrSlot) Error!void {
    return rename_impl(from, to) catch |e| rig.failText(out, e, from);
}

pub fn make_dir(path: []const u8, parents: bool, out: rig.ErrSlot) Error!void {
    return make_dir_impl(path, parents) catch |e| rig.failText(out, e, path);
}

pub fn exists_at(path: []const u8, out: rig.ErrSlot) Error!bool {
    return exists_at_impl(path) catch |e| rig.failText(out, e, path);
}

pub fn remove(path: []const u8, out: rig.ErrSlot) Error!bool {
    return remove_impl(path) catch |e| rig.failText(out, e, path);
}

pub fn unlink(path: []const u8, out: rig.ErrSlot) Error!bool {
    return unlink_impl(path) catch |e| rig.failText(out, e, path);
}

pub fn rmdir(path: []const u8, out: rig.ErrSlot) Error!bool {
    return rmdir_impl(path) catch |e| rig.failText(out, e, path);
}

pub fn realpath(path: []const u8, out: rig.ErrSlot) Error!?rig.String {
    return realpath_impl(path) catch |e| rig.failText(out, e, path);
}

pub fn read_link(path: []const u8, out: rig.ErrSlot) Error!?rig.String {
    return read_link_impl(path) catch |e| rig.failText(out, e, path);
}

pub fn stat_into(path: []const u8, info: *rig.List(i64), out: rig.ErrSlot) Error!bool {
    return stat_into_impl(path, info) catch |e| rig.failText(out, e, path);
}

pub fn dir_entries(path: []const u8, names: *rig.List(rig.String), codes: *rig.List(i64), out: rig.ErrSlot) Error!bool {
    return dir_entries_impl(path, names, codes) catch |e| rig.failText(out, e, path);
}

pub fn open_fd(path: []const u8, wait: bool, out: rig.ErrSlot) Error!?i64 {
    return open_fd_impl(path, wait) catch |e| rig.failText(out, e, path);
}

pub fn create_fd(path: []const u8, parents: bool, out: rig.ErrSlot) Error!i64 {
    return create_fd_impl(path, parents) catch |e| rig.failText(out, e, path);
}

pub fn read_from(fd: i64, into: *rig.String, max: i64, out: rig.ErrSlot) Error!i64 {
    return read_from_impl(fd, into, max) catch |e| {
        var buf: [rig.net.path_max]u8 = undefined;
        return rig.failText(out, e, rig.net.fdPath(fd, &buf));
    };
}

pub fn sync_fd(fd: i64, how: i64, out: rig.ErrSlot) Error!void {
    return sync_fd_impl(fd, how) catch |e| {
        var buf: [rig.net.path_max]u8 = undefined;
        return rig.failText(out, e, rig.net.fdPath(fd, &buf));
    };
}

