//! On arm64 macOS, where a preempted program's own code lies in an
//! executable Zig linked from objects whose program section
//! (`__TEXT,__rig_text`, `rt.preempt_section`) kept its flags, written
//! into the runtime's word for it (`sched.CodeWord`).
//!
//! Zig 0.17's Mach-O linker folds every section of instructions into
//! `__TEXT,__text`, and makes the stubs that carry a call past 128 MiB
//! (`<target>__thunk`) only there. It lays out its input objects in the
//! order of their paths, each object's `__text` functions and then its
//! `__rig_text` ones, so the program's code is one run of functions for
//! each object, cut wherever the linker put a group of stubs. The
//! program's functions are named by the objects' symbols: those defined
//! in a `__rig_text` and in no other section of code. In the executable,
//! each function runs to the next symbol, and a run of the program's
//! functions ends at the first that is not one of them (the runtime's,
//! Zig's library, a stub). So a run holds only code the objects put in
//! `__rig_text`, which test/cli/preempt_section.sh checks there.
//!
//! Writing the word changes a page the linker's ad hoc signature hashed:
//! that page's hash is written again in each code directory.

const std = @import("std");

/// As `sched.max_code_ranges`.
pub const max_code_ranges = 64;
const code_magic = "rig-code-ranges!";
const word_len = code_magic.len + 16 + 16 * max_code_ranges;

pub const Error = error{
    /// A file is not a 64-bit Mach-O image, or its commands run past it.
    NotMachO,
    /// The executable names no function in `__text`: a `--strip` build.
    NoSymbols,
    NoProgramCode,
    TooManyRanges,
    NoCodeWord,
    /// A code directory that is not SHA-256's.
    UnknownSignature,
};

/// Write into `exe`, linked from `objects`, where the program's code
/// lies, and how many ranges it holds.
pub fn seal(allocator: std.mem.Allocator, io: std.Io, exe: []const u8, objects: []const []const u8) !usize {
    var program: std.StringHashMapUnmanaged(void) = .empty;
    var other: std.StringHashMapUnmanaged(void) = .empty;
    for (objects) |path| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
        const img = try Image.parse(allocator, bytes);
        var it = img.symbols(bytes);
        while (it.next()) |s| {
            const sect = img.section(s.sect) orelse continue;
            if (sect.is("__TEXT", "__rig_text"))
                try program.put(allocator, s.name, {})
            else if (sect.isCode())
                try other.put(allocator, s.name, {});
        }
    }
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, exe, allocator, .unlimited);
    const img = try Image.parse(allocator, bytes);
    const ranges = try programRanges(allocator, img, bytes, &program, &other);
    const at = try writeWord(img, bytes, ranges);
    try resign(img, bytes, at, at + word_len);
    var f = try std.Io.Dir.cwd().openFile(io, exe, .{ .mode = .read_write });
    defer f.close(io);
    try f.writePositionalAll(io, bytes, 0);
    return ranges.len;
}

/// The runs of the program's functions in `img`'s `__text`.
fn programRanges(allocator: std.mem.Allocator, img: Image, bytes: []const u8, program: *const std.StringHashMapUnmanaged(void), other: *const std.StringHashMapUnmanaged(void)) ![]const [2]u64 {
    var text_index: ?u8 = null;
    for (img.sections, 0..) |s, k| {
        if (s.is("__TEXT", "__text")) text_index = @intCast(k + 1);
    }
    const ti = text_index orelse return error.NoProgramCode;
    const text = img.section(ti).?;
    const Fn = struct { at: u64, program: bool };
    var fns: std.ArrayList(Fn) = .empty;
    var it = img.symbols(bytes);
    while (it.next()) |s| {
        if (s.sect != ti) continue;
        // A name in both, as two objects' local functions of one name,
        // counts as the runtime's: a signal never stops it.
        const mine = program.contains(s.name) and !other.contains(s.name) and !std.mem.endsWith(u8, s.name, "__thunk");
        try fns.append(allocator, .{ .at = s.value, .program = mine });
    }
    if (fns.items.len == 0) return error.NoSymbols;
    std.mem.sort(Fn, fns.items, {}, struct {
        fn less(_: void, a: Fn, b: Fn) bool {
            return a.at < b.at or (a.at == b.at and !a.program and b.program);
        }
    }.less);
    var ranges: std.ArrayList([2]u64) = .empty;
    var i: usize = 0;
    while (i < fns.items.len) {
        // Every name at one address: the program's only if all are.
        const start = fns.items[i].at;
        var mine = true;
        while (i < fns.items.len and fns.items[i].at == start) : (i += 1) mine = mine and fns.items[i].program;
        const end = if (i < fns.items.len) fns.items[i].at else text.addr + text.size;
        if (!mine) continue;
        if (ranges.items.len > 0 and ranges.items[ranges.items.len - 1][1] == start)
            ranges.items[ranges.items.len - 1][1] = end
        else
            try ranges.append(allocator, .{ start, end });
    }
    if (ranges.items.len == 0) return error.NoProgramCode;
    if (ranges.items.len > max_code_ranges) return error.TooManyRanges;
    return ranges.items;
}

/// Write `ranges` into the one word in `bytes`; where it lies in the file.
fn writeWord(img: Image, bytes: []u8, ranges: []const [2]u64) !usize {
    const i = std.mem.indexOf(u8, bytes, code_magic) orelse return error.NoCodeWord;
    if (std.mem.indexOfPos(u8, bytes, i + code_magic.len, code_magic) != null) return error.NoCodeWord;
    if (bytes.len - i < word_len) return error.NoCodeWord;
    const self = img.addressOf(i) orelse return error.NoCodeWord;
    const word = bytes[i + code_magic.len ..];
    std.mem.writeInt(u64, word[0..8], ranges.len, .little);
    std.mem.writeInt(u64, word[8..16], self, .little);
    for (0..max_code_ranges) |r| {
        const range: [2]u64 = if (r < ranges.len) ranges[r] else .{ 0, 0 };
        std.mem.writeInt(u64, word[16 + 16 * r ..][0..8], range[0], .little);
        std.mem.writeInt(u64, word[24 + 16 * r ..][0..8], range[1], .little);
    }
    return i;
}

/// Hash again, in each code directory of `img`'s signature, the pages
/// that hold the file's bytes `lo` to `hi`. An image with no signature
/// needs none.
fn resign(img: Image, bytes: []u8, lo: usize, hi: usize) !void {
    if (img.sig_size == 0) return;
    const blob = bytes[img.sig_off..][0..img.sig_size];
    if (big(u32, blob, 0) != 0xfade0cc0) return error.UnknownSignature;
    const count = big(u32, blob, 8);
    for (0..count) |k| {
        const kind = big(u32, blob, 12 + 8 * k);
        const off = big(u32, blob, 16 + 8 * k);
        if (kind != 0 and (kind < 0x1000 or kind >= 0x1005)) continue;
        const cd = blob[off..];
        if (big(u32, cd, 0) != 0xfade0c02) return error.UnknownSignature;
        const hash_offset = big(u32, cd, 16);
        const slots = big(u32, cd, 28);
        const limit: usize = big(u32, cd, 32);
        if (cd[36] != 32 or cd[37] != 2) return error.UnknownSignature;
        const page = @as(usize, 1) << @intCast(cd[39]);
        var p = lo / page;
        while (p * page < hi and p < slots) : (p += 1) {
            const from = p * page;
            const to = @min(from + page, limit);
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(bytes[from..to], &digest, .{});
            @memcpy(cd[hash_offset + 32 * p ..][0..32], &digest);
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
    flags: u32,

    fn is(s: *const Section, seg: []const u8, name: []const u8) bool {
        return std.mem.eql(u8, std.mem.sliceTo(&s.seg, 0), seg) and std.mem.eql(u8, std.mem.sliceTo(&s.name, 0), name);
    }

    fn isCode(s: *const Section) bool {
        return s.flags & (std.macho.S_ATTR_PURE_INSTRUCTIONS | std.macho.S_ATTR_SOME_INSTRUCTIONS) != 0;
    }
};

const Segment = struct { vmaddr: u64, fileoff: u64, filesize: u64 };

/// What `seal` reads of a Mach-O image: its sections in order (a
/// symbol's `n_sect` counts from 1), segments, symbols, and signature.
const Image = struct {
    sections: []Section,
    segments: []Segment,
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
        var segments: std.ArrayList(Segment) = .empty;
        var img: Image = .{ .sections = &.{}, .segments = &.{} };
        var at: usize = 32;
        for (0..ncmds) |_| {
            const cmd = try little(u32, b, at);
            const size = try little(u32, b, at + 4);
            switch (cmd) {
                0x19 => { // LC_SEGMENT_64
                    try segments.append(allocator, .{ .vmaddr = try little(u64, b, at + 24), .fileoff = try little(u64, b, at + 40), .filesize = try little(u64, b, at + 48) });
                    const n = try little(u32, b, at + 64);
                    for (0..n) |k| {
                        const s = at + 72 + 80 * k;
                        if (s + 80 > b.len) return error.NotMachO;
                        try sections.append(allocator, .{
                            .name = b[s..][0..16].*,
                            .seg = b[s + 16 ..][0..16].*,
                            .addr = try little(u64, b, s + 32),
                            .size = try little(u64, b, s + 40),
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
        img.segments = segments.items;
        return img;
    }

    fn section(img: Image, n_sect: u8) ?*const Section {
        if (n_sect == 0 or n_sect > img.sections.len) return null;
        return &img.sections[n_sect - 1];
    }

    /// The address the file's byte `off` is loaded at.
    fn addressOf(img: Image, off: usize) ?u64 {
        for (img.segments) |s| {
            if (off >= s.fileoff and off < s.fileoff + s.filesize) return s.vmaddr + (off - s.fileoff);
        }
        return null;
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
