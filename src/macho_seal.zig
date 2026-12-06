//! On arm64 macOS, where a preempted program's own code lies in an
//! executable Zig linked from objects whose program section
//! (`__TEXT,__rig_text`, `rt.preempt_section`) kept its flags, written
//! into the runtime's word for it (code_word.zig, `sched.CodeWord`).
//!
//! Zig 0.17's Mach-O linker folds every section of instructions into
//! `__TEXT,__text`, and makes there the stubs that carry a call past
//! 128 MiB (`<target>__thunk`). It lays out its input objects in the
//! order of their paths, each object's `__text` functions and then its
//! `__rig_text` ones, so the program's code is one run of functions for
//! each object, cut wherever the linker put something else among them.
//!
//! The program's functions are named by the objects' symbols: those
//! defined in a `__rig_text` and in no other section of code, each as
//! long as its object says (to the next symbol of the section, or its
//! end). In the executable a run of them ends where the last one ends;
//! the bytes from there to the next symbol must be zero, the linker's
//! padding, or the code there has no name and the seal fails. So a range
//! holds only code the objects put in `__rig_text`, which
//! test/cli/preempt_section.sh checks there, whatever the linker adds
//! without a symbol of its own. A name in both kinds of section, or an
//! address shared with another name, counts as the runtime's: a signal
//! never stops a task there.
//!
//! Writing the word changes a page the linker's ad hoc signature hashed:
//! that page's hash is written again in each code directory, and every
//! page is checked against its hash before the file is written.

const std = @import("std");
const code_word = @import("code_word.zig");

pub const max_code_ranges = code_word.max_ranges;
const word_len = @sizeOf(code_word.CodeWord);

pub const Error = error{
    /// A file is not a 64-bit Mach-O image, or its commands or tables
    /// run past it.
    NotMachO,
    /// The executable names no function in `__text`: a `--strip` build.
    NoSymbols,
    NoProgramCode,
    /// Code with no symbol of its own follows one of the program's
    /// functions.
    UnnamedCode,
    TooManyRanges,
    /// No section `__DATA,__rig_word` of one word.
    NoCodeWord,
    /// A signature that is not one SHA-256 code directory per slot as
    /// the linker writes it, or whose hashes do not hold.
    UnknownSignature,
};

/// The names the objects define: each program function's lengths (one
/// for each object that defines it), and the names of other code.
const Names = struct {
    program: std.StringHashMapUnmanaged(std.ArrayList(u64)) = .empty,
    other: std.StringHashMapUnmanaged(void) = .empty,

    fn addObject(names: *Names, allocator: std.mem.Allocator, bytes: []const u8) !void {
        const img = try Image.parse(allocator, bytes);
        const Sym = struct { at: u64, name: []const u8 };
        var rig: std.ArrayList(Sym) = .empty;
        var rig_end: u64 = 0;
        var it = img.symbols(bytes);
        while (it.next()) |s| {
            const sect = img.section(s.sect) orelse continue;
            if (sect.is("__TEXT", "__rig_text")) {
                try rig.append(allocator, .{ .at = s.value, .name = s.name });
                rig_end = sect.addr + sect.size;
            } else if (sect.isCode()) try names.other.put(allocator, s.name, {});
        }
        std.mem.sort(Sym, rig.items, {}, struct {
            fn less(_: void, a: Sym, b: Sym) bool {
                return a.at < b.at;
            }
        }.less);
        for (rig.items, 0..) |s, k| {
            var next = rig_end;
            for (rig.items[k + 1 ..]) |t| if (t.at > s.at) {
                next = t.at;
                break;
            };
            const gop = try names.program.getOrPut(allocator, s.name);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(allocator, next - s.at);
        }
    }

    fn isProgram(names: *const Names, name: []const u8) bool {
        return names.program.contains(name) and !names.other.contains(name);
    }
};

/// Write into `exe`, linked from `objects`, where the program's code
/// lies; how many ranges it holds.
pub fn seal(allocator: std.mem.Allocator, io: std.Io, exe: []const u8, objects: []const []const u8) !usize {
    var names: Names = .{};
    for (objects) |path| try names.addObject(allocator, try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited));
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, exe, allocator, .unlimited);
    const img = try Image.parse(allocator, bytes);
    const ranges = try programRanges(allocator, img, bytes, &names);
    const at = try writeWord(img, bytes, ranges);
    try resign(img, bytes, at, at + word_len);
    try verify(img, bytes);
    // Only the word and the signature change.
    var f = try std.Io.Dir.cwd().openFile(io, exe, .{ .mode = .read_write });
    defer f.close(io);
    try f.writePositionalAll(io, bytes[at..][0..word_len], at);
    if (img.sig_size > 0) try f.writePositionalAll(io, bytes[img.sig_off..][0..img.sig_size], img.sig_off);
    return ranges.len;
}

/// The runs of the program's functions in `img`'s `__text`.
fn programRanges(allocator: std.mem.Allocator, img: Image, bytes: []const u8, names: *const Names) ![]const [2]u64 {
    var text_index: ?u8 = null;
    for (img.sections, 0..) |s, k| {
        if (s.is("__TEXT", "__text")) text_index = @intCast(k + 1);
    }
    const ti = text_index orelse return error.NoProgramCode;
    const text = img.section(ti).?;
    if (text.offset + text.size > bytes.len) return error.NotMachO;
    const Fn = struct { at: u64, name: []const u8, program: bool };
    var fns: std.ArrayList(Fn) = .empty;
    var it = img.symbols(bytes);
    while (it.next()) |s| {
        if (s.sect != ti) continue;
        try fns.append(allocator, .{ .at = s.value, .name = s.name, .program = names.isProgram(s.name) });
    }
    if (fns.items.len == 0) return error.NoSymbols;
    std.mem.sort(Fn, fns.items, {}, struct {
        fn less(_: void, a: Fn, b: Fn) bool {
            return a.at < b.at;
        }
    }.less);
    var ranges: std.ArrayList([2]u64) = .empty;
    var last_was_program = false;
    var i: usize = 0;
    while (i < fns.items.len) {
        // Every name at one address: the program's only if all are.
        const start = fns.items[i].at;
        const first = i;
        var mine = true;
        while (i < fns.items.len and fns.items[i].at == start) : (i += 1) mine = mine and fns.items[i].program;
        const next = if (i < fns.items.len) fns.items[i].at else text.addr + text.size;
        defer last_was_program = mine;
        if (!mine) continue;
        var lens: std.ArrayList(u64) = .empty;
        for (fns.items[first..i]) |f| try lens.appendSlice(allocator, names.program.get(f.name).?.items);
        const end = try functionEnd(bytes, text, start, next, lens.items);
        // A function right after another of the program's, with only
        // padding between, extends its range.
        if (last_was_program and ranges.items.len > 0)
            ranges.items[ranges.items.len - 1][1] = end
        else
            try ranges.append(allocator, .{ start, end });
    }
    if (ranges.items.len == 0) return error.NoProgramCode;
    if (ranges.items.len > max_code_ranges) return error.TooManyRanges;
    return ranges.items;
}

/// Where the program's function at `start` ends, the next symbol at
/// `next`: the shortest of `lens`, the lengths its objects gave it, after
/// which only zeros lie up to `next`; `next` itself if every length
/// reaches it. Fails if nonzero bytes with no symbol follow every length.
fn functionEnd(bytes: []const u8, text: *const Section, start: u64, next: u64, lens: []const u64) !u64 {
    var best: ?u64 = null;
    var reaches = false;
    for (lens) |len| {
        if (start + len >= next) {
            reaches = true;
            continue;
        }
        const from = text.offset + (start + len - text.addr);
        const to = text.offset + (next - text.addr);
        if (std.mem.allEqual(u8, bytes[from..to], 0)) best = @min(best orelse len, len);
    }
    if (best) |len| return start + len;
    if (reaches) return next;
    return error.UnnamedCode;
}

/// Write `ranges` into the word, alone in its section; where it lies in
/// the file.
fn writeWord(img: Image, bytes: []u8, ranges: []const [2]u64) !usize {
    var word_sect: ?*const Section = null;
    for (img.sections) |*s| {
        if (s.is(code_word.macho_segment, code_word.macho_section)) word_sect = s;
    }
    const s = word_sect orelse return error.NoCodeWord;
    if (s.size != word_len or s.offset + word_len > bytes.len) return error.NoCodeWord;
    const i: usize = s.offset;
    if (!std.mem.eql(u8, bytes[i..][0..code_word.magic.len], code_word.magic)) return error.NoCodeWord;
    const word = bytes[i + code_word.magic.len ..];
    std.mem.writeInt(u64, word[0..8], ranges.len, .little);
    std.mem.writeInt(u64, word[8..16], s.addr, .little);
    for (0..max_code_ranges) |r| {
        const range: [2]u64 = if (r < ranges.len) ranges[r] else .{ 0, 0 };
        std.mem.writeInt(u64, word[16 + 16 * r ..][0..8], range[0], .little);
        std.mem.writeInt(u64, word[24 + 16 * r ..][0..8], range[1], .little);
    }
    return i;
}

/// A code directory of the signature: its hash slots and pages.
const Directory = struct {
    cd: []u8,
    hash_offset: usize,
    slots: usize,
    limit: usize,
    page: usize,

    fn slot(d: Directory, p: usize) *[32]u8 {
        return d.cd[d.hash_offset + 32 * p ..][0..32];
    }
};

/// Each code directory of `img`'s signature; none when it has none.
fn directories(img: Image, bytes: []u8, out: *[8]Directory) ![]Directory {
    if (img.sig_size == 0) return out[0..0];
    const blob = bytes[img.sig_off..][0..img.sig_size];
    if (blob.len < 12 or big(u32, blob, 0) != 0xfade0cc0) return error.UnknownSignature;
    const count = big(u32, blob, 8);
    if (12 + 8 * @as(u64, count) > blob.len) return error.UnknownSignature;
    var n: usize = 0;
    for (0..count) |k| {
        const kind = big(u32, blob, 12 + 8 * k);
        const off = big(u32, blob, 16 + 8 * k);
        if (kind != 0 and (kind < 0x1000 or kind >= 0x1005)) continue;
        if (off + 40 > blob.len) return error.UnknownSignature;
        const cd = blob[off..];
        if (big(u32, cd, 0) != 0xfade0c02) return error.UnknownSignature;
        const len = big(u32, cd, 4);
        if (len > cd.len or len < 40) return error.UnknownSignature;
        // SHA-256, 32 bytes a page.
        if (cd[36] != 32 or cd[37] != 2 or cd[39] < 9 or cd[39] > 24) return error.UnknownSignature;
        const d: Directory = .{ .cd = cd[0..len], .hash_offset = big(u32, cd, 16), .slots = big(u32, cd, 28), .limit = big(u32, cd, 32), .page = @as(usize, 1) << @intCast(cd[39]) };
        if (d.hash_offset + 32 * d.slots > len or d.limit > img.sig_off or d.slots != (d.limit + d.page - 1) / d.page) return error.UnknownSignature;
        if (n == out.len) return error.UnknownSignature;
        out[n] = d;
        n += 1;
    }
    if (n == 0) return error.UnknownSignature;
    return out[0..n];
}

/// Hash again, in each code directory of `img`'s signature, the pages
/// that hold the file's bytes `lo` to `hi`. An image with no signature
/// needs none.
fn resign(img: Image, bytes: []u8, lo: usize, hi: usize) !void {
    var buf: [8]Directory = undefined;
    for (try directories(img, bytes, &buf)) |d| {
        var p = lo / d.page;
        while (p * d.page < hi and p < d.slots) : (p += 1) {
            const from = p * d.page;
            std.crypto.hash.sha2.Sha256.hash(bytes[from..@min(from + d.page, d.limit)], d.slot(p), .{});
        }
    }
}

/// Fail unless every page of `img` matches its hash in each code
/// directory: a seal the kernel would refuse is not written.
fn verify(img: Image, bytes: []u8) !void {
    var buf: [8]Directory = undefined;
    for (try directories(img, bytes, &buf)) |d| {
        for (0..d.slots) |p| {
            const from = p * d.page;
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(bytes[from..@min(from + d.page, d.limit)], &digest, .{});
            if (!std.mem.eql(u8, &digest, d.slot(p))) return error.UnknownSignature;
        }
    }
}

fn big(comptime T: type, b: []const u8, at: usize) T {
    return std.mem.readInt(T, b[at..][0..@sizeOf(T)], .big);
}

fn little(comptime T: type, b: []const u8, at: usize) !T {
    if (at + @sizeOf(T) > b.len) return error.NotMachO;
    return std.mem.readInt(T, b[at..][0..@sizeOf(T)], .little);
}

const Section = struct {
    seg: [16]u8,
    name: [16]u8,
    addr: u64,
    size: u64,
    offset: u32,
    flags: u32,

    fn is(s: *const Section, seg: []const u8, name: []const u8) bool {
        return std.mem.eql(u8, std.mem.sliceTo(&s.seg, 0), seg) and std.mem.eql(u8, std.mem.sliceTo(&s.name, 0), name);
    }

    fn isCode(s: *const Section) bool {
        return s.flags & (std.macho.S_ATTR_PURE_INSTRUCTIONS | std.macho.S_ATTR_SOME_INSTRUCTIONS) != 0;
    }
};

/// What `seal` reads of a Mach-O image: its sections in order (a
/// symbol's `n_sect` counts from 1), symbols, and signature.
const Image = struct {
    sections: []Section,
    symoff: u32 = 0,
    nsyms: u32 = 0,
    stroff: u32 = 0,
    strsize: u32 = 0,
    sig_off: u32 = 0,
    sig_size: u32 = 0,

    fn parse(allocator: std.mem.Allocator, b: []const u8) !Image {
        if (try little(u32, b, 0) != std.macho.MH_MAGIC_64) return error.NotMachO;
        const ncmds = try little(u32, b, 16);
        var sections: std.ArrayList(Section) = .empty;
        var img: Image = .{ .sections = &.{} };
        var at: usize = 32;
        for (0..ncmds) |_| {
            const cmd = try little(u32, b, at);
            const size = try little(u32, b, at + 4);
            switch (cmd) {
                0x19 => { // LC_SEGMENT_64
                    const n = try little(u32, b, at + 64);
                    for (0..n) |k| {
                        const s = at + 72 + 80 * k;
                        if (s + 80 > b.len) return error.NotMachO;
                        try sections.append(allocator, .{
                            .name = b[s..][0..16].*,
                            .seg = b[s + 16 ..][0..16].*,
                            .addr = try little(u64, b, s + 32),
                            .size = try little(u64, b, s + 40),
                            .offset = try little(u32, b, s + 48),
                            .flags = try little(u32, b, s + 64),
                        });
                    }
                },
                0x2 => { // LC_SYMTAB
                    img.symoff = try little(u32, b, at + 8);
                    img.nsyms = try little(u32, b, at + 12);
                    img.stroff = try little(u32, b, at + 16);
                    img.strsize = try little(u32, b, at + 20);
                },
                0x1d => { // LC_CODE_SIGNATURE
                    img.sig_off = try little(u32, b, at + 8);
                    img.sig_size = try little(u32, b, at + 12);
                },
                else => {},
            }
            if (size == 0) return error.NotMachO;
            at += size;
        }
        if (@as(u64, img.symoff) + 16 * @as(u64, img.nsyms) > b.len or @as(u64, img.stroff) + img.strsize > b.len) return error.NotMachO;
        if (@as(u64, img.sig_off) + img.sig_size > b.len) return error.NotMachO;
        img.sections = sections.items;
        return img;
    }

    fn section(img: Image, n_sect: u8) ?*const Section {
        if (n_sect == 0 or n_sect > img.sections.len) return null;
        return &img.sections[n_sect - 1];
    }

    const Symbol = struct { name: []const u8, sect: u8, value: u64 };

    /// Its symbols defined in a section, debugging entries left out.
    fn symbols(img: Image, b: []const u8) SymbolIterator {
        return .{ .img = img, .b = b };
    }

    const SymbolIterator = struct {
        img: Image,
        b: []const u8,
        k: u32 = 0,

        fn next(it: *SymbolIterator) ?Symbol {
            while (it.k < it.img.nsyms) {
                const at = it.img.symoff + 16 * it.k;
                it.k += 1;
                const strx = std.mem.readInt(u32, it.b[at..][0..4], .little);
                const kind = it.b[at + 4];
                if (kind & 0xe0 != 0 or kind & 0x0e != 0x0e) continue;
                if (strx >= it.img.strsize) continue;
                const strs = it.b[it.img.stroff..][0..it.img.strsize];
                return .{ .name = std.mem.sliceTo(strs[strx..], 0), .sect = it.b[at + 5], .value = std.mem.readInt(u64, it.b[at + 8 ..][0..8], .little) };
            }
            return null;
        }
    };
};

/// A Mach-O image for the tests: one segment of the given sections,
/// each section's bytes at its offset, and a symbol table.
const TestImage = struct {
    const Sect = struct { seg: []const u8 = "__TEXT", name: []const u8, addr: u64, data: []const u8, flags: u32 = 0x80000400 };
    const Sym = struct { name: []const u8, sect: u8, value: u64 };

    fn build(allocator: std.mem.Allocator, sects: []const Sect, syms: []const Sym) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        const header_len = 32 + 72 + 80 * sects.len + 24;
        var data_at: u64 = std.mem.alignForward(u64, header_len, 16);
        var offsets: std.ArrayList(u64) = .empty;
        for (sects) |s| {
            try offsets.append(allocator, data_at);
            data_at += std.mem.alignForward(u64, s.data.len, 16);
        }
        const symoff = data_at;
        var strs: std.ArrayList(u8) = .empty;
        try strs.append(allocator, 0);
        const stroff = symoff + 16 * syms.len;
        try out.resize(allocator, stroff);
        @memset(out.items, 0);
        const w = struct {
            fn int(b: []u8, at: usize, comptime T: type, v: T) void {
                std.mem.writeInt(T, b[at..][0..@sizeOf(T)], v, .little);
            }
        }.int;
        const b = out.items;
        w(b, 0, u32, std.macho.MH_MAGIC_64);
        w(b, 16, u32, 2);
        w(b, 20, u32, @intCast(header_len - 32));
        w(b, 32, u32, 0x19);
        w(b, 36, u32, @intCast(72 + 80 * sects.len));
        w(b, 32 + 64, u32, @intCast(sects.len));
        for (sects, offsets.items, 0..) |s, off, k| {
            const at = 32 + 72 + 80 * k;
            @memcpy(b[at..][0..s.name.len], s.name);
            @memcpy(b[at + 16 ..][0..s.seg.len], s.seg);
            w(b, at + 32, u64, s.addr);
            w(b, at + 40, u64, s.data.len);
            w(b, at + 48, u32, @intCast(off));
            w(b, at + 64, u32, s.flags);
            @memcpy(b[off..][0..s.data.len], s.data);
        }
        const st = 32 + 72 + 80 * sects.len;
        w(b, st, u32, 0x2);
        w(b, st + 4, u32, 24);
        w(b, st + 8, u32, @intCast(symoff));
        w(b, st + 12, u32, @intCast(syms.len));
        w(b, st + 16, u32, @intCast(stroff));
        for (syms, 0..) |s, k| {
            const at = symoff + 16 * k;
            w(b, at, u32, @intCast(strs.items.len));
            b[at + 4] = 0x0e;
            b[at + 5] = s.sect;
            w(b, at + 8, u64, s.value);
            try strs.appendSlice(allocator, s.name);
            try strs.append(allocator, 0);
        }
        w(out.items, st + 20, u32, @intCast(strs.items.len));
        try out.appendSlice(allocator, strs.items);
        return out.items;
    }
};

test "the program's code: each run of its functions, to the end of the last, cut by anything else" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The object: two program functions of 0x10 and 0x18 bytes in its
    // `__rig_text`, a third of 0x10, and a runtime function in `__text`.
    // `dup` is in both kinds of section: the runtime's.
    const obj = try TestImage.build(a, &.{
        .{ .name = "__text", .addr = 0, .data = &(@as([0x40]u8, @splat(0xaa))) },
        .{ .name = "__rig_text", .addr = 0x100, .data = &(@as([0x48]u8, @splat(0xbb))) },
    }, &.{
        .{ .name = "_rt", .sect = 1, .value = 0 },
        .{ .name = "_dup", .sect = 1, .value = 0x20 },
        .{ .name = "_p1", .sect = 2, .value = 0x100 },
        .{ .name = "_p2", .sect = 2, .value = 0x110 },
        .{ .name = "_p3", .sect = 2, .value = 0x128 },
        .{ .name = "_dup", .sect = 2, .value = 0x138 },
    });
    var names: Names = .{};
    try names.addObject(a, obj);
    try std.testing.expect(names.isProgram("_p1") and !names.isProgram("_dup") and !names.isProgram("_rt"));
    try std.testing.expectEqual(@as(u64, 0x18), names.program.get("_p2").?.items[0]);

    // The executable: p1 and p2 with padding between (one range), a stub,
    // p3 (cut from them), then `dup`.
    var text: [0x100]u8 = @splat(0);
    @memset(text[0x00..0x10], 0xbb); // p1
    @memset(text[0x20..0x38], 0xbb); // p2
    @memset(text[0x40..0x4c], 0xcc); // x__thunk
    @memset(text[0x50..0x60], 0xbb); // p3
    @memset(text[0x70..0x80], 0xbb); // dup
    const exe_syms = [_]TestImage.Sym{
        .{ .name = "_p1", .sect = 1, .value = 0x1000 },
        .{ .name = "_p2", .sect = 1, .value = 0x1020 },
        .{ .name = "_x__thunk", .sect = 1, .value = 0x1040 },
        .{ .name = "_p3", .sect = 1, .value = 0x1050 },
        .{ .name = "_dup", .sect = 1, .value = 0x1070 },
    };
    const exe = try TestImage.build(a, &.{.{ .name = "__text", .addr = 0x1000, .data = &text }}, &exe_syms);
    const img = try Image.parse(a, exe);
    const ranges = try programRanges(a, img, exe, &names);
    try std.testing.expectEqualSlices([2]u64, &.{ .{ 0x1000, 0x1038 }, .{ 0x1050, 0x1060 } }, ranges);

    // Code with no symbol after p3: the seal fails.
    var unnamed = text;
    @memset(unnamed[0x64..0x68], 0xdd);
    const exe2 = try TestImage.build(a, &.{.{ .name = "__text", .addr = 0x1000, .data = &unnamed }}, &exe_syms);
    try std.testing.expectError(error.UnnamedCode, programRanges(a, try Image.parse(a, exe2), exe2, &names));

    // A runtime name at a program function's address cuts it out.
    const shared = exe_syms ++ [_]TestImage.Sym{.{ .name = "_rt", .sect = 1, .value = 0x1020 }};
    const exe3 = try TestImage.build(a, &.{.{ .name = "__text", .addr = 0x1000, .data = &text }}, &shared);
    try std.testing.expectEqualSlices([2]u64, &.{ .{ 0x1000, 0x1010 }, .{ 0x1050, 0x1060 } }, try programRanges(a, try Image.parse(a, exe3), exe3, &names));

    // A stripped executable names nothing.
    const bare = try TestImage.build(a, &.{.{ .name = "__text", .addr = 0x1000, .data = &text }}, &.{});
    try std.testing.expectError(error.NoSymbols, programRanges(a, try Image.parse(a, bare), bare, &names));
}

test "more runs than the word holds fail" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const n = max_code_ranges + 1;
    var obj_syms: [2 * n]TestImage.Sym = undefined;
    var exe_syms: [2 * n]TestImage.Sym = undefined;
    var names_buf: [2 * n][8]u8 = undefined;
    for (0..2 * n) |k| {
        const name = try std.fmt.bufPrint(&names_buf[k], "_f{d}", .{k});
        const mine = k % 2 == 0;
        obj_syms[k] = .{ .name = name, .sect = @as(u8, if (mine) 2 else 1), .value = @as(u64, if (mine) 0x10000 else 0) + 0x10 * k };
        exe_syms[k] = .{ .name = name, .sect = 1, .value = 0x1000 + 0x10 * k };
    }
    const obj = try TestImage.build(a, &.{
        .{ .name = "__text", .addr = 0, .data = &(@as([0x10 * 2 * n]u8, @splat(1))) },
        .{ .name = "__rig_text", .addr = 0x10000, .data = &(@as([0x10 * 2 * n]u8, @splat(1))) },
    }, &obj_syms);
    var names: Names = .{};
    try names.addObject(a, obj);
    const exe = try TestImage.build(a, &.{.{ .name = "__text", .addr = 0x1000, .data = &(@as([0x10 * 2 * n]u8, @splat(1))) }}, &exe_syms);
    try std.testing.expectError(error.TooManyRanges, programRanges(a, try Image.parse(a, exe), exe, &names));
}

test "a page changed and hashed again passes codesign; unhashed, it fails" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .macos or builtin.cpu.arch != .aarch64) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    // This test's own executable, which Zig's linker signed ad hoc.
    const self = try std.process.executablePathAlloc(io, a);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const original = try std.Io.Dir.cwd().readFileAlloc(io, self, a, .unlimited);
    const img = try Image.parse(a, original);
    var data: ?*const Section = null;
    for (img.sections) |*s| {
        if (s.is("__DATA", "__data") and s.size >= 64) data = s;
    }
    const d = data orelse return error.SkipZigTest;
    const dir = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    for ([_]bool{ true, false }) |hash_again| {
        const bytes = try a.dupe(u8, original);
        // 48 bytes across a page boundary where there is one, else at the start.
        const page = 16384;
        const lo: usize = if ((d.offset + d.size) / page > d.offset / page) (d.offset / page + 1) * page - 24 else d.offset;
        for (bytes[lo..][0..48], 0..) |*b, k| b.* = @truncate(k ^ 0x5a);
        if (hash_again) {
            try resign(img, bytes, lo, lo + 48);
            try verify(img, bytes);
        } else try std.testing.expectError(error.UnknownSignature, verify(img, bytes));
        const path = try std.fmt.allocPrint(a, "{s}/copy-{}", .{ dir, hash_again });
        var f = try std.Io.Dir.cwd().createFile(io, path, .{});
        try f.writePositionalAll(io, bytes, 0);
        f.close(io);
        const r = try std.process.run(a, io, .{ .argv = &.{ "codesign", "-v", "--strict", path }, .stdout_limit = .limited(1 << 16), .stderr_limit = .limited(1 << 16) });
        try std.testing.expectEqual(hash_again, r.term.success());
    }
}
