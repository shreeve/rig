//! Rig's allocator for release builds: a heap per thread, as mimalloc
//! keeps one, whose small blocks take no lock. A heap hands out small
//! blocks (up to
//! `max_small` bytes) from free lists, one per size class, which it fills
//! from pages of its own segments, a class's first blocks from a page
//! its classes share (`nextCarve`); a block freed on the thread whose heap
//! made it goes back on that heap's list with no atomic operation, and
//! one freed on another thread (a task's value that moved to another
//! core) goes on the owning heap's remote list, for the owner to take
//! back when its own list runs out: a block of at most 1 KiB waits with
//! others of its heap and class, and up to 16 go with one
//! compare-and-swap (`freeSmall`). A large block under 16 MiB (`span_max`) is a span: a run of
//! 4 KiB units of one of its heap's span segments, 32 MiB of the
//! segments' region each, so taking one, growing one, and freeing one
//! map and unmap nothing. A span freed, on any thread, goes back to its
//! segment's heap and joins the free spans beside it (`freeSpan`); a
//! request takes the first units of a free span that fits, the smallest
//! by bin: one of its own heap's whose pages are resident, else such a
//! one of another heap's, else one whose pages fault in again, else
//! units never handed out at the end of its segment (`allocLargeFrom`).
//! A span that grows takes the free span after it, or is copied into a
//! free span whose pages are resident, or takes the units after it at
//! its segment's end, as a List that is its segment's last span does;
//! else it is copied into a new block (`remap`). A large block that
//! shrinks and stays large, as a List fitted to its length, keeps its
//! place and gives back what lies past its new length (`shrinkLarge`).
//! Any thread may free,
//! grow, or take a heap's spans, so they are under the one lock a heap
//! has (`Spans`), which no system call is made under. A heap keeps its
//! free spans' pages resident while those spans are no more than its
//! settled peak, the most it has had handed out in spans just after a
//! free, less what is handed out now, and `keep_large` more
//! (`spanBound`): so a growth's moment, the old span and the new one
//! handed out together, does not raise what it may keep, and tables
//! built and dropped again and again take their pages from its own.
//! Past that it gives a free span's pages back to the system and keeps
//! the span cold, by address (`coolSpans`), and a span freed by a heap
//! that does not fault in ahead (`faultsAhead`), as a server's
//! worker's, stays resident only within `keep_resident` bytes. A block
//! of 16 MiB or more is a mapping of its own: the heap that frees it
//! keeps it for the next request it fits, and keeps the rest of it
//! apart (`takeKept`), within the same bound of its own
//! (`keepBound`), resident or cold as a span is (`cold`), and one that
//! grows moves its pages when no kept block fits (`mremap` on Linux,
//! `movePages` on macOS), as does a span that grows past 16 MiB on
//! macOS when it starts on a page.
//! Segments are never unmapped: memory freed stays for reuse. A worker that has slept a while trims
//! its heap (`trimIdle`): it gives back the pages of its free spans and
//! kept large blocks and, on Linux, each class page whose blocks are all
//! free, and puts what stays free on its remote lists, where any heap that would
//! otherwise take a new page may take it (`takeDonated`), so the memory
//! a burst of tasks freed serves the thread that works on. On Linux,
//! a heap that does much of the program's work, one that has taken from
//! the system most of what every heap has or more than one segment's
//! worth, faults in at once the memory it is about to fill (`prefault`).
//! Every new segment, every span segment, and every new large block of
//! 2 MiB or more mapped on its own asks for huge pages, each while the
//! system has free 2 MiB blocks for it and a few more (`hugeFreeFor`),
//! counted on the node of the thread that asks (`freeHugeBlocks`): on
//! Trig they take 41 to 67% fewer cycles walking page tables, for 2.5
//! to 3.4% more peak memory on a large project and 6 to 8% on a tiny
//! one (`huge_large`). The advice lasts a range's life, so a reading
//! that finds 8 free blocks or fewer withdraws it from every segment,
//! span segment, and reserved Table that asked (`withdrawHuge`), whose
//! later faults would otherwise compact memory to find a 2 MiB block. A
//! segment that gets huge pages is never faulted in ahead, as its first
//! write to each 2 MiB faults all of it in; one of small pages is, a
//! class's page at a time, and 1 MiB at a time once its heap has taken
//! 64 MiB (`faultFresh`). What
//! a request does follows the system's mode for transparent huge pages,
//! read once from /sys (`adviceFor`): under `madvise` it is as above,
//! with no test where `defrag` is `defer` or `never`, as no fault
//! compacts there; under `always`, where every range gets huge pages
//! unasked and asking would make its faults compact, nothing asks for
//! huge pages, and what should keep small pages (a Table's first
//! 2 MiB, a task's stack) asks for them; under `never` nothing asks, and
//! /proc/buddyinfo is never read. A reserved Table asks only for a heap
//! that faults in ahead, waiting for the one that reserved it to come to
//! (`tableWaits`). In a program with a preemption monitor, under
//! `madvise` with a `defrag` that compacts, a reserved Table asks for
//! nothing and is kept instead: the keeper, on the monitor's thread
//! (`keepTables`), faults its next pages in ahead of the program, small,
//! keeps its first 2 MiB small, and makes each later 2 MiB piece a huge
//! page before the program reaches it, while a reading has free blocks
//! for it: the piece asks for huge pages once the frontier is within
//! 512 KiB of it, and is faulted in once within 32 KiB (`keepAhead`), so
//! a Table holds no more than its next piece unwritten. Where a piece
//! falls back to small pages, the keeper backs off and instead makes
//! each piece wholly written, one behind the frontier, a huge page
//! (`MADV_COLLAPSE`).
//! Reserved Tables (`table.zig`) take ranges of an address space of
//! their own, which none of this touches (`reserveTable`). On the Mac,
//! `os.exit` may unmap the segments' region and the Tables' regions on
//! several workers before the process ends (`exitRanges`,
//! `sched.tearDown`).
//!
//! A thread that ends gives its heap back (`threadExit`), and the next
//! thread to start takes it, with what it holds.
//!
//! A task's record is a block of the heap of the thread that makes the
//! task (`allocRecord`, `sched.spawn`), outside the program's counts.
//!
//! In a program that reads `os.memory` (`counts`), each heap counts the
//! bytes and blocks its thread takes and gives back, and adds them to the
//! program's totals in batches. Debug builds keep the leak checker's path
//! (`runtime.zig`, `defaultAllocator`).

const std = @import("std");
const builtin = @import("builtin");
const split = @import("split.zig");
const sched = @import("sched.zig");

// Unit 0 of a split build defines every cell of this file
// (`split.cell`).
comptime {
    if (split.on and split.main) _ = .{
        taken_all,
        kept_reading,
        huge_asked,
        region_next,
        region_end,
        region_lock,
        tables_lock,
        table_regions,
        table_region_kept,
        table_region_count,
        table_next,
        table_end,
        tables_unmapped,
        table_free,
        table_free_count,
        tables_asked_huge,
        table_waiting,
        table_waiting_count,
        thp_mode,
        table_holes,
        table_hole_count,
        table_live,
        keeping,
        keeper,
        kept_segments,
        segments_kept,
        segments_unkept,
        segments_refused,
        total_live,
        total_peak,
        total_allocs,
        owner_lost,
        spare_heaps,
        spare_lock,
        all_heaps,
        donors,
        mapped_lock,
        mapped_spans,
        mapped_count,
        exe_file,
        span_spare,
    };
}

/// Whether the heaps count what they hand out: only in a program that
/// names `os.memory` (`Config.memory`, and in this file's tests). Any
/// other program's allocator is the same code without the counting, so
/// the counts cost it nothing.
pub const counts = builtin.is_test or @import("runtime.zig").config.memory;

/// A segment: `segment_size` bytes, aligned to their size, so a block's
/// segment is its address rounded down. Its first page holds its header.
const segment_size: usize = 4 << 20;
/// Small blocks are carved from pages of this size, one class per page.
const page_size: usize = 64 << 10;
const pages_per_segment = segment_size / page_size;

/// A class's first range to carve, of a class of at most `starter_max`
/// bytes, is `starter_len` bytes of a page its heap's classes share
/// (`Heap.nextCarve`), 8 KiB aligned, which aligns any block of such a
/// class as its own page would.
const starter_len: usize = 8 << 10;
const starter_max: usize = 4 << 10;

comptime {
    std.debug.assert(page_size % starter_len == 0);
    std.debug.assert(starter_max <= starter_len);
}

/// Linux's `MADV_POPULATE_WRITE` (5.14 and later), which Zig's
/// `std.os.linux.MADV` does not name.
const madv_populate_write: u32 = 23;

/// What every heap has taken from the system together (`Heap.taken`).
var taken_all_var: std.atomic.Value(usize) = .init(0);
const taken_all = split.cell(&taken_all_var, "alloc.taken_all");

/// A heap faults in ahead while it has taken from the system at least
/// this many times what every other heap has together (`leads`).
const prefault_lead: usize = 4;

/// A heap that has taken this much from the system, two segments' worth,
/// faults in ahead whatever the others have taken (`faultsAhead`).
const prefault_big: usize = 2 * segment_size;

/// A heap that has taken this much from the system faults in a segment
/// of small pages `prefault_window` bytes at a time (`faultFresh`), where
/// one that has taken less faults in each class's page as the class
/// takes it: a small program writes few of its pages, and one that has
/// filled sixteen segments fills the next.
const prefault_windows_from: usize = 64 << 20;

/// What a heap past `prefault_windows_from` faults in at once of a
/// segment of small pages, in bytes and in pages.
const prefault_window: usize = 1 << 20;
const window_pages = prefault_window / page_size;

/// Of a large block's pages, how many bytes to fault in at once: a List
/// that doubles into a block fills, on average, its old elements and
/// half the room after them, so a new block faults in its first three
/// quarters, and a block that grows by `mremap` half the bytes it gains;
/// at most `prefault_large` bytes, so a huge block's untouched room still
/// faults as it is reached. Rounded down to whole pages.
fn likelyFilled(len: usize) usize {
    return @min(len, prefault_large) & ~(std.heap.pageSize() - 1);
}

/// The most of a large block faulted in at once.
const prefault_large: usize = 8 << 20;

/// Faults in the `len` bytes at `p` in one call, on Linux, while `h`
/// does much of the program's work (`faultsAhead`), as writing them
/// would, page by page, with one trap each: pages of small ones a class
/// carves blocks from (`faultFresh`), or the part of a large block a List
/// growing into it is likely to fill (`likelyFilled`). It saves a trap
/// per page, and the cycles a program stalls after each, and commits
/// little a program never writes. Elsewhere, or where the system cannot
/// (an older kernel), the pages fault as they are touched.
fn prefault(h: *const Heap, p: usize, len: usize) void {
    if (len == 0) return;
    if (!faultsAhead(h)) return;
    if (builtin.os.tag == .linux) {
        if (builtin.is_test) prefaults_for_test += 1;
        const at: [*]align(std.heap.page_size_min) u8 = @ptrFromInt(p);
        std.posix.madvise(at, len, madv_populate_write) catch {};
    }
}

/// Test only: the calls `prefault` has made on this thread.
threadlocal var prefaults_for_test: usize = 0;

/// Test only: the calls this thread has made to map a large block, to
/// unmap one or a piece of one, and to move one as it grows.
threadlocal var calls_for_test: struct { mmap: usize = 0, munmap: usize = 0, mremap: usize = 0, moves: usize = 0 } = .{};

/// Whether `h` faults in ahead: it leads the heaps (`leads`), or it has
/// taken from the system `prefault_big` bytes or more, more than its
/// first segment, as the heap of each of several parallel checkers does
/// as it fills its segments densely. The workers of a server, or of a
/// program of many small tasks, each keep to one segment, so they fault
/// lazily: each would fault in its first stretch as it starts, and a
/// server's buffers are written sparsely, so faulting in ahead slowed
/// both.
fn faultsAhead(h: *const Heap) bool {
    return h.taken >= prefault_big or leads(h);
}

/// Whether `h` does the program's work: it has taken from the system at
/// least `prefault_lead` times what every other heap has together. A
/// program on one thread always leads, and so does one whose other
/// threads take little, as a blocking-pool thread that reads a file
/// does. In a program of several busy threads, as a server's workers or
/// parallel checkers, none leads. A new heap's first segment counts
/// before it asks, so it leads only a program whose other heaps have
/// taken a quarter of it or less.
fn leads(h: *const Heap) bool {
    const others = taken_all.load(.monotonic) -| h.taken;
    return others * prefault_lead <= h.taken;
}

/// The largest small block.
pub const max_small: usize = 32 << 10;

/// Size classes: 8 to 64 bytes in steps of 8, then eight per doubling to
/// `eighths_max`, so a block wastes at most a ninth of itself, and four
/// per doubling from there to `max_small`. With four a doubling
/// throughout, Trig's peak memory on supabase-studio was 12 MiB higher
/// on the Mac. Past 8 KiB, eight a doubling save little: a class's 64 KiB
/// page holds two or three such blocks, and the room it has left past
/// them, which is all a smaller class would save, is often more
/// (a 22 KiB class leaves 20), and with more classes each heap keeps
/// more pages partly carved, so webpack at four checkers held 2 MiB more.
const class_count = quarter_class + 4 * 2;

/// The first class past `eighths_max`.
const quarter_class = 8 + 8 * 7;
const eighths_max: usize = 8 << 10;

fn classSize(c: usize) usize {
    if (c < 8) return (c + 1) * 8;
    if (c < quarter_class) {
        const k = c - 8;
        const base: usize = @as(usize, 64) << @intCast(k / 8);
        return base + (base / 8) * (k % 8 + 1);
    }
    const k = c - quarter_class;
    const base: usize = eighths_max << @intCast(k / 4);
    return base + (base / 4) * (k % 4 + 1);
}

/// The class of a block of `len` bytes aligned to `alignment`, or null
/// for a large one.
inline fn classOf(len: usize, alignment: std.mem.Alignment) ?usize {
    const a = alignment.toByteUnits();
    if (a <= 8) {
        if (len <= small_table_max) return small_table[(len + 7) >> 3];
        if (len > max_small) return null;
        return classAbove(len);
    }
    return classAligned(len, a);
}

/// The class of `n` bytes, 64 < n <= `max_small`: eight per doubling to
/// `eighths_max`, four past it.
inline fn classAbove(n: usize) usize {
    const log: usize = std.math.log2_int(usize, n - 1); // base < n <= 2 * base
    if (n > eighths_max) {
        const step = (n - 1 - (@as(usize, 1) << @intCast(log))) >> @intCast(log - 2); // 0..3
        return quarter_class + (log - 13) * 4 + step;
    }
    const shift: u6 = @intCast(log - 3); // an eighth of base
    const step = (n - 1 - (@as(usize, 1) << @intCast(log))) >> shift; // 0..7
    return 8 + (log - 6) * 8 + step;
}

fn classAligned(len: usize, a: usize) ?usize {
    @branchHint(.unlikely);
    if (a > page_size) return null;
    const n = std.mem.alignForward(usize, @max(len, 8), a);
    if (n > max_small) return null;
    var k = if (n <= 64) (n - 1) / 8 else classAbove(n);
    // A class whose size is not a multiple of the alignment is passed by.
    while (k < class_count and classSize(k) % a != 0) k += 1;
    return if (k < class_count) k else null;
}

/// The classes of sizes up to `small_table_max`, by size in eighths. A
/// `Class`, so an entry indexes `Heap.free` with no bounds check.
const small_table_max = 1024;
const small_table: [small_table_max / 8 + 1]Class = blk: {
    var t: [small_table_max / 8 + 1]Class = undefined;
    for (&t, 0..) |*e, i| {
        const n = @max(i * 8, 8);
        e.* = if (n <= 64) (n - 1) / 8 else classAbove(n);
    }
    break :blk t;
};

/// A class, as the fast paths carry it: its type bounds it below
/// `free_slots`.
const Class = u7;
const free_slots = 1 << @bitSizeOf(Class);

comptime {
    std.debug.assert(classSize(class_count - 1) == max_small);
    std.debug.assert(class_count <= free_slots);
}

const Block = struct { next: ?*Block };

/// A segment's header, at its start.
const Segment = struct {
    /// The heap that made the segment, which owns its blocks.
    heap: *Heap,
    /// Pages handed out so far; the first is the header's.
    used: usize,
    /// Its pages given back to the system by `trimIdle`, a bit each, for
    /// `newPage` to hand out again, and the heap's next segment that has
    /// any (`Heap.released`).
    released: u64 = 0,
    next_released: ?*Segment = null,
    /// Whether it gets huge pages, on Linux: it asked for them, or gets
    /// them unasked (`ask`). Its first write to each 2 MiB then faults
    /// all of it in, so none of it is faulted in ahead (`faultFresh`).
    huge: bool = false,
    /// Its pages below this one were faulted in ahead, a window at a
    /// time (`faultFresh`).
    faulted: usize = 0,
    /// Whether the keeper makes its pieces huge once its heap has handed
    /// out all their pages (`keepSegment`): it asked for nothing, and its
    /// pages fault small. Its pages below `populated` the keeper has
    /// faulted in, small, on the monitor's thread (`keepSegments`); its
    /// heap faults in those past them itself (`faultFresh`).
    kept: bool = false,
    populated: usize = 0,
    /// Its pages whose ranges several classes carve, a bit each
    /// (`Heap.nextCarve`), which `trimIdle` never gives back.
    starter: u64 = 0,
    /// `trimIdle`'s count of each page's blocks on its heap's free
    /// lists, and their class, valid while `trim` is the heap's `trims`;
    /// and the next segment that count has reached.
    trim: u32 = 0,
    free_count: [pages_per_segment]u16 = undefined,
    class: [pages_per_segment]Class = undefined,
    next_trimmed: ?*Segment = null,
};

/// What a thread allocates from.
pub const Heap = struct {
    /// A free list per class: `free_slots` of them, so a `Class` indexes
    /// it with no bounds check; those past `class_count` stay empty.
    free: [free_slots]?*Block = @splat(null),
    /// Blocks other threads freed, which this heap takes back when its
    /// own list of their class runs out.
    remote: [class_count]std.atomic.Value(?*Block) = @splat(.init(null)),
    /// The page each class carves its next blocks from, and where.
    carve: [class_count]usize = @splat(0),
    carve_end: [class_count]usize = @splat(0),
    /// The page whose ranges classes carve their first blocks from, from
    /// `starter` on (`nextCarve`).
    starter: usize = 0,
    starter_end: usize = 0,
    /// The segment pages come from.
    segment: ?*Segment = null,
    /// Large blocks that are mappings of their own (`span_max`), freed
    /// and kept for the next, their pages resident.
    kept: Kept = .{},
    /// Large blocks freed and kept whose pages past the first were given
    /// back to the system (`decommit`): a heap that does not fault in
    /// ahead keeps only `keep_resident` bytes resident.
    cold: Kept = .{},
    /// The bytes of the large blocks this heap has handed out as
    /// mappings of their own and not had back, and the most they have
    /// been just after a free, its settled peak (`keepBound`).
    large_live: usize = 0,
    large_peak: usize = 0,
    /// What this thread counted and has not yet added to the program's
    /// totals (`count`); nothing in a program that does not count.
    pending: Pending = .{},
    /// The next heap given back by a thread that ended (`threadExit`).
    next_free: ?*Heap = null,
    /// In a safe build, the thread that owns it (`threadToken`).
    owner: usize = 0,
    /// The bytes this heap has taken from the system: its segments, the
    /// spans it carved and the units they grew by at a segment's end,
    /// and the large blocks it mapped and the growth it moved them by,
    /// never less for those given back (`leads`).
    taken: usize = 0,
    /// Whether Tables this heap reserved wait for it to fault in ahead
    /// before they ask for huge pages (`tableWaits`).
    tables_wait: bool = false,
    /// Whether its first segment keeps small pages for its first 2 MiB
    /// (`startSmall`).
    start_small: bool = false,
    /// Its first segment with pages `trimIdle` gave back.
    released: ?*Segment = null,
    /// How many times `trimIdle` has counted its free blocks.
    trims: u32 = 0,
    /// What it had taken from the system (`taken`) at its last trim
    /// (`trimWorth`).
    taken_at_trim: usize = 0,
    /// Whether its thread sleeps and has given its free blocks away
    /// (`trimIdle`), for other heaps to take (`takeDonated`).
    donor: std.atomic.Value(bool) = .init(false),
    /// The heap made before it (`all_heaps`).
    all_next: ?*Heap = null,
    /// Its large blocks under `span_max` bytes: its span segments' free
    /// spans, which other threads free into and take from (`Spans`).
    spans: Spans = .{},
    /// Blocks of other heaps its thread freed, by class, that wait to go
    /// onto their heap's remote list a batch at a time (`freeSmall`):
    /// its own thread's alone, on lines of their own.
    outgoing: [out_class + 1]Outgoing align(64) = @splat(.{}),

    /// `n` more bytes taken from the system.
    fn took(h: *Heap, n: usize) void {
        h.taken += n;
        _ = taken_all.fetchAdd(n, .monotonic);
        if (h.tables_wait and faultsAhead(h)) askWaitingTables(h);
    }

    fn alloc(h: *Heap, c: usize) ?[*]u8 {
        return h.allocFrom(c, null);
    }

    /// `alloc`, and whether the block was carved: never handed out
    /// before, in a segment mapped afresh and never given back, so all
    /// zero (`allocZeroed`). One from a free list holds its old bytes.
    inline fn allocFrom(h: *Heap, c: usize, carved: ?*bool) ?[*]u8 {
        mustOwn(h);
        if (h.free[c]) |b| {
            h.free[c] = b.next;
            prefetchNext(b.next);
            return @ptrCast(b);
        }
        if (h.remote[c].load(.monotonic) != null) {
            if (h.remote[c].swap(null, .acquire)) |list| {
                h.free[c] = list.next;
                prefetchNext(list.next);
                return @ptrCast(list);
            }
        }
        const size = classSize(c);
        if (h.carve[c] + size > h.carve_end[c]) {
            // Before a new page, blocks an idle heap gave away.
            if (donors.load(.monotonic) != 0) if (takeDonated(h, c)) |list| {
                h.free[c] = list.next;
                return @ptrCast(list);
            };
            if (!h.nextCarve(c, size)) return null;
        }
        if (carved) |f| f.* = true;
        const p = h.carve[c];
        h.carve[c] += size;
        return @ptrFromInt(p);
    }

    /// Gives class `c`, of blocks of `size` bytes, its next range to
    /// carve: false when the system has no memory for it. A class's first
    /// range, of a class of at most `starter_max` bytes, is `starter_len`
    /// bytes of a page the heap's classes share (`Heap.starter`), as
    /// most classes of a small program hold a few blocks: a heap's first
    /// blocks of its 56 such classes then take 7 pages where they took
    /// 56, a light heap keeps to one segment, and in a segment of huge
    /// pages they share one 2 MiB page, not three. A class past its
    /// first range, or larger, takes a page of its own: a class past its
    /// first page fills its pages, so the next is faulted in whole; of a
    /// class's first page, only the first block's system pages, as a
    /// class that outgrew 8 KiB may still hold a few more blocks.
    fn nextCarve(h: *Heap, c: usize, size: usize) bool {
        @branchHint(.unlikely);
        const again = h.carve_end[c] != 0;
        if (!again and size <= starter_max) {
            if (h.starter == h.starter_end) {
                const page = h.newPage(starter_len) orelse return false;
                const s = segmentOf(@ptrFromInt(page));
                s.starter |= @as(u64, 1) << @intCast((page - @intFromPtr(s)) / page_size);
                h.starter = page;
                h.starter_end = page + page_size;
            } else {
                const s = segmentOf(@ptrFromInt(h.starter));
                h.faultFresh(s, h.starter, starter_len);
            }
            h.carve[c] = h.starter;
            h.carve_end[c] = h.starter + starter_len - starter_len % size;
            h.starter += starter_len;
            return true;
        }
        const fills = again and !inStarter(h.carve_end[c] - 1);
        const page = h.newPage(if (fills) page_size else std.mem.alignForward(usize, size, std.heap.pageSize())) orelse return false;
        h.carve[c] = page;
        h.carve_end[c] = page + page_size - page_size % size;
        return true;
    }

    /// Whether the byte at `p`, of a segment of small blocks, is in a
    /// page several classes carve (`Segment.starter`).
    fn inStarter(p: usize) bool {
        const s = segmentOf(@ptrFromInt(p));
        return s.starter >> @intCast((p - @intFromPtr(s)) / page_size) & 1 != 0;
    }

    /// A page for a class to carve, which is about to write its first
    /// `fill` bytes.
    fn newPage(h: *Heap, fill: usize) ?usize {
        // A page `trimIdle` gave back first: its system pages fault in
        // again, zeroed, as it is carved, a small page at a time even in
        // a segment of huge pages, whose huge page the giving back split.
        if (h.released) |s| {
            const k = @ctz(s.released);
            s.released &= s.released - 1;
            if (s.released == 0) h.released = s.next_released;
            const p = @intFromPtr(s) + k * page_size;
            prefault(h, p, fill);
            return p;
        }
        if (h.segment) |s| if (s.used < pages_per_segment) {
            const p = @intFromPtr(s) + s.used * page_size;
            // The keeper reads it (`keepSegments`).
            @atomicStore(usize, &s.used, s.used + 1, .monotonic);
            h.faultFresh(s, p, fill);
            return p;
        };
        const s = mapSegment() orelse return null;
        h.took(segment_size);
        // In a program whose monitor keeps Tables, its pieces are made
        // huge once full, by the keeper (`keepSegment`).
        if (builtin.os.tag == .linux) if (keepSegmentSlot()) |slot| {
            s.* = .{ .heap = h, .used = 2, .kept = true };
            keepSegment(slot, @intFromPtr(s));
            h.segment = s;
            h.faultFresh(s, @intFromPtr(s) + page_size, fill);
            return @intFromPtr(s) + page_size;
        };
        // Every segment asks for huge pages, a heap's first as its
        // later ones: a TLB entry then covers 2 MiB of its blocks, and a
        // fault fills 2 MiB, which costs a heap that keeps to one
        // segment, as a server's worker's, up to 2 MiB it has not
        // written. A worker started ahead of the work keeps small pages
        // for its first segment's first 2 MiB (`startSmall`).
        const first_small = h.start_small and h.segment == null;
        const huge = builtin.os.tag == .linux and if (first_small) firstHalfSmall(@intFromPtr(s)) else ask(@intFromPtr(s), segment_size, .huge);
        // The header's page, of a segment of small pages: with the
        // segment's first window, or alone, each page then faulting in
        // as its class takes it (`faultFresh`).
        const windows = h.taken >= prefault_windows_from;
        if (!huge) prefault(h, @intFromPtr(s), if (windows) prefault_window else std.heap.pageSize());
        s.* = .{ .heap = h, .used = 2, .huge = huge, .faulted = if (windows) window_pages else 0 };
        h.segment = s;
        h.faultFresh(s, @intFromPtr(s) + page_size, fill);
        return @intFromPtr(s) + page_size;
    }

    /// The first segment, at `s`, of a heap marked `start_small`: its
    /// first 2 MiB keep small pages and its second asks for huge ones,
    /// and it counts as a segment of small pages (`Segment.huge`).
    fn firstHalfSmall(s: usize) bool {
        _ = ask(s, huge_page, .small);
        _ = ask(s + huge_page, segment_size - huge_page, .huge);
        return false;
    }

    /// Fault in ahead `page` of `s`, never handed out before, whose
    /// class is about to write its first `fill` bytes (`prefault`), on
    /// Linux. A segment of huge pages needs none: its first write to
    /// each 2 MiB faults all of it in with one trap, so a call for each
    /// of its 32 pages would find all but the first mapped. A segment of
    /// small pages faults in the page's first `fill` bytes, until its
    /// heap has taken `prefault_windows_from`; from then on, with one
    /// call, every page from this one to the end of its
    /// `prefault_window`, which the heap's classes take next.
    fn faultFresh(h: *Heap, s: *Segment, page: usize, fill: usize) void {
        if (builtin.os.tag != .linux or s.huge) return;
        if (s.kept) {
            // The keeper faults in its pages ahead; one it has not
            // reached, the heap faults in as it would a page of a segment
            // of small pages, but never a window ahead, which would commit
            // what the keeper keeps small.
            if ((page - @intFromPtr(s)) / page_size < @atomicLoad(usize, &s.populated, .monotonic)) return;
            return prefault(h, page, fill);
        }
        if (h.taken < prefault_windows_from) return prefault(h, page, fill);
        const k = (page - @intFromPtr(s)) / page_size;
        if (k < s.faulted) return;
        const end = (k / window_pages + 1) * window_pages;
        prefault(h, page, (end - k) * page_size);
        s.faulted = end;
    }

    /// A block of `bytes` taken (`allocs` 1) or given back (negative
    /// `bytes`, `allocs` 0): counted on this heap, and added to the
    /// program's totals once the heap is `flush_bytes` or `flush_allocs`
    /// from them.
    inline fn count(h: *Heap, bytes: isize, allocs: u32) void {
        h.pending.bytes += bytes;
        h.pending.allocs += allocs;
        if (h.pending.bytes >= flush_bytes or h.pending.bytes <= -flush_bytes or h.pending.allocs >= flush_allocs) h.flush();
    }

    /// Add what this heap counted to the program's totals, and raise the
    /// peak to what the program now holds.
    fn flush(h: *Heap) void {
        @branchHint(.cold);
        const now = total_live.fetchAdd(h.pending.bytes, .monotonic) + h.pending.bytes;
        _ = total_allocs.fetchAdd(h.pending.allocs, .monotonic);
        h.pending = .{};
        _ = total_peak.fetchMax(now, .monotonic);
    }

    /// Give back `p`, a block of class `c`, on `h`, the running thread's
    /// heap, read in a frame that switches no fiber before this returns
    /// (`freeSlow`, `freeRecord`). Its own block goes on its free list.
    /// Another heap's of at most `small_table_max` bytes waits in
    /// `h.outgoing[c]` with others of that heap, and they go onto its
    /// remote list together once `out_batch` wait, when a block of
    /// another heap takes the slot, or when the thread trims or ends:
    /// so the frees of a value made on another thread, as a task's
    /// result dropped where it was taken, cost one compare-and-swap a
    /// batch, not one a block. A waiting block keeps its page from a
    /// trim (`trimPages`), as a block handed out does.
    fn freeSmall(h: *Heap, p: [*]u8, c: usize) void {
        const owner = segmentOf(p).heap;
        const b = blockOf(p);
        mustOwn(h);
        if (owner == h) {
            b.next = h.free[c];
            h.free[c] = b;
            return;
        }
        if (c > out_class) return pushRemote(owner, c, b, b);
        const o = &h.outgoing[c];
        if (o.owner != owner) {
            o.flush(c);
            o.* = .{ .owner = owner, .last = b };
        }
        b.next = o.first;
        o.first = b;
        o.count += 1;
        if (o.count == out_batch) o.flush(c);
    }
};

/// The blocks from `first` to `last`, linked, onto `owner`'s remote list
/// of class `c` with one compare-and-swap, on any thread: its release
/// publishes their links to the owner, which takes the list with acquire.
fn pushRemote(owner: *Heap, c: usize, first: *Block, last: *Block) void {
    var top = owner.remote[c].load(.monotonic);
    while (true) {
        last.next = top;
        top = owner.remote[c].cmpxchgWeak(top, first, .release, .monotonic) orelse return;
    }
}

/// A heap's waiting blocks of one class, all of `owner`'s: `count` of
/// them, linked from `first` to `last` (`Heap.freeSmall`).
const Outgoing = struct {
    owner: ?*Heap = null,
    first: ?*Block = null,
    last: ?*Block = null,
    count: u8 = 0,

    fn flush(o: *Outgoing, c: usize) void {
        if (o.first) |f| pushRemote(o.owner.?, c, f, o.last.?);
        o.* = .{};
    }
};

/// The blocks a batch holds, and the largest class batched: a block of
/// at most `small_table_max` bytes, as the fast paths serve.
const out_batch = 16;
const out_class = small_table[small_table_max / 8];

// -----------------------------------------------------------------------------
// An idle heap
// -----------------------------------------------------------------------------

/// Give back to the system what the running thread's heap holds free, as
/// its worker has slept a while (`sched.sleep`): a heap's free blocks
/// serve only its own thread, so those of a worker that ran a burst of
/// tasks and then sleeps, while another thread does the program's work,
/// would stay resident for nothing. It takes back the blocks other
/// threads freed into it (`Heap.remote`), gives back the pages of its
/// free spans and kept large blocks (`decommit`), keeping them cold, by
/// address, and on
/// Linux gives back each 64 KiB page of a class whose every block is on
/// its free list (`MADV_DONTNEED`), for `newPage` to hand out again,
/// zeroed, to any class. Gives the bytes given back.
pub fn trimIdle() usize {
    return trimHeap(my_heap().* orelse return 0);
}

/// Whether the running thread's heap is worth trimming as its worker
/// sleeps (`sched.sleep`): it has grown by half since its last trim
/// (`trimIdle`), and by a segment at least, or taken a segment since it
/// was made (`trimGrowth`). A heap
/// that has not grown since has given back or handed out what it held then, so
/// a worker that pauses again and again, as one between the short tasks
/// of a server or of bench/tasks does, sleeps as it would with no trim,
/// with no timeout to wake it, and trims again only once its heap grows.
pub fn trimWorth() bool {
    return worthTrimming(my_heap().* orelse return false);
}

fn worthTrimming(h: *const Heap) bool {
    return h.taken -| h.taken_at_trim >= trimGrowth(h.taken_at_trim);
}

/// How much a heap that held `at_trim` bytes at its last trim grows
/// before its worker's next sleep trims it again (`trimWorth`): half of
/// that, and a segment at least, so a worker that has carved its first
/// segment, or mapped as much in large blocks, trims once. A trim walks
/// every free block of its heap, so trims spaced by a fraction of the
/// heap walk, over a whole run, at most three times what the heap ends
/// with, and a heap that grows to 1 GiB trims about 14 times, not 256.
fn trimGrowth(at_trim: usize) usize {
    return @max(segment_size, at_trim / 2);
}

fn trimHeap(h: *Heap) usize {
    mustOwn(h);
    for (&h.outgoing, 0..) |*o, c| o.flush(c);
    h.taken_at_trim = h.taken;
    // Every page the trim gives back goes in one batch (`Batch`), given
    // back last, with its spans' (`coolSpans`). A kept block is this
    // heap's alone, so no thread takes it before then.
    var b: Batch = .{};
    var given: usize = 0;
    while (lastHeld(&h.kept)) |j| {
        const f = unkeep(&h.kept, j, 0).?;
        const p = @intFromPtr(f);
        const len = f.len;
        given += b.add(p, len);
        keepPiece(&h.cold, p, len);
    }
    // A big heap's free lists hold millions of blocks, cold, and its
    // worker comes back to work only once the trim is done: it walks
    // each list once, to count its blocks per page on Linux and to find
    // its last block, and again only a list with a page to give back.
    // The blocks other threads freed into it (`Heap.remote`) join the
    // list it walks.
    if (builtin.os.tag == .linux) {
        h.trims +%= 1;
        if (h.trims == 0) h.trims = 1;
    }
    var touched: ?*Segment = null;
    var tails: [class_count]?*Block = @splat(null);
    for (0..class_count) |c| {
        const late = if (h.remote[c].load(.monotonic) != null) h.remote[c].swap(null, .acquire) else null;
        const own_tail = walkFree(h, h.free[c], c, &touched);
        const late_tail = walkFree(h, late, c, &touched);
        if (own_tail) |t| t.next = late else h.free[c] = late;
        tails[c] = late_tail orelse own_tail;
    }
    if (builtin.os.tag == .linux) given += trimPages(h, touched, &tails, &b);
    given += coolSpans(h, true, &b);
    b.flush();
    // What stays free goes on its remote lists, where its own next
    // allocation takes it back, and meanwhile another heap may.
    for (0..class_count) |c| {
        const list = h.free[c] orelse continue;
        h.free[c] = null;
        pushRemote(h, c, list, tails[c].?);
    }
    if (!h.donor.load(.monotonic)) {
        h.donor.store(true, .monotonic);
        _ = donors.fetchAdd(1, .monotonic);
    }
    return given;
}

/// Walk a free list of `h`'s class `c` (`trimHeap`): on Linux, count each
/// of its blocks on its page in its segment's header, listing in
/// `touched` each segment first counted in this trim, for `trimPages`.
/// Gives its last block.
fn walkFree(h: *Heap, list: ?*Block, c: usize, touched: *?*Segment) ?*Block {
    var last: ?*Block = null;
    var b = list;
    while (b) |x| : (b = x.next) {
        last = x;
        if (builtin.os.tag != .linux) continue;
        const s = segmentOf(@ptrCast(x));
        // A block another heap gave away stays on the list.
        if (s.heap != h) continue;
        if (s.trim != h.trims) {
            s.trim = h.trims;
            s.free_count = @splat(0);
            s.next_trimmed = touched.*;
            touched.* = s;
        }
        const k = (@intFromPtr(x) - @intFromPtr(s)) / page_size;
        s.free_count[k] += 1;
        s.class[k] = @intCast(c);
    }
    return last;
}

/// The pages of `h`'s classes whose every block is on its free list, as
/// `walkFree` counted them in the `touched` segments: taken off the
/// lists, whose last blocks `tails` keeps, and given back to the system,
/// a run of neighbors at a time. A block on the list is free, and those
/// other threads free meanwhile go to `Heap.remote`, which this leaves
/// alone, so no page given back holds a block anyone uses or will free.
/// The pages go in the trim's batch `b`; only this heap's `newPage`
/// hands them out again, after the trim.
fn trimPages(h: *Heap, touched: ?*Segment, tails: *[class_count]?*Block, b: *Batch) usize {
    // A page is wholly free when its count is every block it was carved
    // into: a page still being carved holds fewer on the list than that.
    // Only the lists of the classes with such a page are walked again.
    var whole_classes: u128 = 0;
    var it = touched;
    while (it) |s| : (it = s.next_trimmed) {
        for (1..s.used) |k| {
            const n = s.free_count[k];
            // A page several classes carve is never wholly one class's.
            if (n == 0 or n != page_size / classSize(s.class[k]) or s.starter >> @intCast(k) & 1 != 0) {
                s.free_count[k] = 0;
            } else whole_classes |= @as(u128, 1) << s.class[k];
        }
    }
    if (whole_classes == 0) return 0;
    for (0..class_count) |c| {
        if (whole_classes >> @intCast(c) & 1 == 0) continue;
        var at = &h.free[c];
        var last: ?*Block = null;
        while (at.*) |x| {
            const s = segmentOf(@ptrCast(x));
            if (s.heap == h and s.free_count[(@intFromPtr(x) - @intFromPtr(s)) / page_size] != 0) {
                at.* = x.next;
            } else {
                last = x;
                at = &x.next;
            }
        }
        tails[c] = last;
    }
    var given: usize = 0;
    it = touched;
    while (it) |s| : (it = s.next_trimmed) {
        var whole: u64 = 0;
        for (1..s.used) |k| if (s.free_count[k] != 0) {
            whole |= @as(u64, 1) << @intCast(k);
        };
        if (whole == 0) continue;
        var bits = whole;
        while (bits != 0) {
            const first = @ctz(bits);
            const run = @ctz(~(bits >> @intCast(first)));
            // From the byte before the run: `add` takes the pages past
            // the one that holds its first byte.
            _ = b.add(@intFromPtr(s) + first * page_size - 1, run * page_size + 1);
            bits &= ~(((@as(u64, 1) << @intCast(run)) - 1) << @intCast(first));
        }
        given += @popCount(whole) * page_size;
        if (s.released == 0) {
            s.next_released = h.released;
            h.released = s;
        }
        s.released |= whole;
    }
    return given;
}

// -----------------------------------------------------------------------------
// Large blocks
// -----------------------------------------------------------------------------

/// A freed large block, kept: its header at its start.
const LargeFree = struct { next: ?*LargeFree, len: usize };

const large_buckets = 4 * 40;
const large_words = (large_buckets + 63) / 64;

/// Freed large blocks kept, by bucket (four per doubling of pages, each
/// block at least its bucket's size); which buckets hold any, a bit
/// each; and how many bytes they hold.
const Kept = struct {
    large: [large_buckets]?*LargeFree = @splat(null),
    held: [large_words]u64 = @splat(0),
    bytes: usize = 0,
};

/// The most bytes of freed large blocks a heap that does not fault in
/// ahead (`faultsAhead`) keeps resident; the pages of those it frees past
/// them go back to the system (`decommit`), and the blocks stay kept, by
/// address, for its next (`Heap.cold`). The workers of a server each
/// take blocks that other workers freed and free blocks others made, so
/// what each keeps follows a random walk that grows with time. Kept
/// resident up to `keepBound`, a 22-worker server with 64 KiB values held
/// 60 MB, where with this bound it holds 39 MB at the same speed, and
/// xmalloc-test's freeing threads, which never allocate, kept 16 MiB each
/// (docs/history/records/2026-10/mem-both/).
/// A heap that does the program's work, as each of Trig's checkers', keeps
/// every block resident, within `keepBound`.
const keep_resident: usize = 1 << 20;

/// Give the pages of the kept block of `len` bytes at `p` back to the
/// system, those wholly inside it but its first, which holds its header:
/// on Linux with `MADV_DONTNEED`, which lowers what the program holds at
/// once, as `MADV_FREE` does only when the system runs short
/// (xmalloc-test held 289 MB with `MADV_FREE` and 93 MB with this, on
/// pup), and on macOS with `MADV_FREE_REUSABLE`. A span need not begin or
/// end on a system page (`span_unit`), and the pages it shares with the
/// spans beside it stay. Its addresses stay the heap's, and its pages
/// fault in again, zeroed, as the block is used. Gives the bytes given
/// back.
fn decommit(p: usize, len: usize) usize {
    const r = innerPages(p, len) orelse return 0;
    const advice: u32 = if (builtin.os.tag == .linux) std.os.linux.MADV.DONTNEED else if (builtin.os.tag.isDarwin()) madv_free_reusable else return 0;
    std.posix.madvise(r.at, r.len, advice) catch return 0;
    return r.len;
}

/// The `len` bytes at `p`, taken from the heap's cold blocks, used
/// again: on macOS the pages `decommit` gave back are claimed
/// (`MADV_FREE_REUSE`), as the system's own allocator does, so they count
/// as the program's again; elsewhere nothing is needed.
fn recommit(p: usize, len: usize) void {
    if (!builtin.os.tag.isDarwin()) return;
    const r = innerPages(p, len) orelse return;
    std.posix.madvise(r.at, r.len, madv_free_reuse) catch {};
}

/// The system pages of the `len` bytes at `p` that lie wholly inside
/// them, past the page that holds `p`, or null if there are none.
fn innerPages(p: usize, len: usize) ?struct { at: [*]align(std.heap.page_size_min) u8, len: usize } {
    const pg = std.heap.pageSize();
    const start = std.mem.alignForward(usize, p + 1, pg);
    const end = std.mem.alignBackward(usize, p + len, pg);
    if (end <= start) return null;
    return .{ .at = @ptrFromInt(start), .len = end - start };
}

/// macOS's `MADV_FREE_REUSABLE` and `MADV_FREE_REUSE`.
const madv_free_reusable: u32 = 7;
const madv_free_reuse: u32 = 8;

/// Pages given back together, as `decommit` gives them back one block
/// at a time. On Linux each call that drops pages interrupts every other
/// core running the program to flush its TLB, however few the pages; one
/// `process_madvise` of the process (`PIDFD_SELF`, Linux 6.15) over many
/// ranges interrupts them once. A trim of a Trig checker's heap (nuxt,
/// eight checkers) gave back about 38 ranges, a `madvise` and a
/// shootdown each, while the last checkers ran. Where Linux refuses,
/// each range gets a `madvise`; elsewhere each is given back as it is
/// added.
const Batch = struct {
    ranges: [batch_max]std.posix.iovec_const = undefined,
    count: usize = 0,
    bytes: usize = 0,
    /// What the ranges are advised: given back, or on Linux asked for
    /// huge pages (`askWaitingTables`).
    advice: u32 = if (builtin.os.tag == .linux) std.os.linux.MADV.DONTNEED else 0,

    /// The pages of the `len` bytes at `p` that `decommit` would give
    /// back. Gives their bytes.
    fn add(b: *Batch, p: usize, len: usize) usize {
        if (builtin.os.tag != .linux) return decommit(p, len);
        const r = innerPages(p, len) orelse return 0;
        if (b.count == batch_max or b.bytes + r.len > batch_bytes_max) b.flush();
        b.ranges[b.count] = .{ .base = r.at, .len = r.len };
        b.count += 1;
        b.bytes += r.len;
        return r.len;
    }

    fn flush(b: *Batch) void {
        const vs = b.ranges[0..b.count];
        defer b.count = 0;
        defer b.bytes = 0;
        if (vs.len == 0) return;
        const self: usize = @bitCast(@as(isize, -10000));
        if (vs.len > 1 and std.os.linux.syscall5(.process_madvise, self, @intFromPtr(vs.ptr), vs.len, b.advice, 0) == b.bytes) return;
        for (vs) |v| std.posix.madvise(@ptrFromInt(@intFromPtr(v.base)), v.len, b.advice) catch {};
    }
};

const batch_max = 64;
/// The most bytes one `process_madvise` advises (Linux's `MAX_RW_COUNT`):
/// a batch past them is two, and a range past them alone is a `madvise`.
const batch_bytes_max: usize = 0x7fff_f000;

/// The bytes a large block takes: under `span_max`, its length rounded
/// up to whole `span_unit`s, a span's; from it, its length rounded up to
/// its bucket's size, so a kept mapping of that bucket, at least its
/// size, fits it. A span takes its units and no more: rounded to its
/// bucket as well, an `ast.NodeRec` block of Trig's, 34.5 KB, took
/// 48 KiB, where it takes 36.
fn largeSize(len: usize) usize {
    const units = std.mem.alignForward(usize, len, span_unit);
    if (units < span_max) return units;
    const pages = std.mem.alignForward(usize, len, std.heap.pageSize());
    const log: usize = std.math.log2_int(usize, pages - 1);
    const base: usize = @as(usize, 1) << @intCast(log);
    const quarter = base / 4;
    return base + quarter * ((pages - base + quarter - 1) / quarter);
}

/// The bytes a large block of `len` takes as a mapping of its own: its
/// `largeSize` in whole system pages. A block under `span_max` is a
/// mapping only when it is aligned past `span_unit` or the segments'
/// region has no room for a span (`allocLargeFrom`).
fn mappedSize(len: usize) usize {
    return std.mem.alignForward(usize, largeSize(len), std.heap.pageSize());
}

/// The bucket of `size` bytes: the largest whose size is `size` or less.
fn largeBucket(size: usize) usize {
    const log: usize = std.math.log2_int(usize, size);
    const base: usize = @as(usize, 1) << @intCast(log);
    const quarter = @max(base / 4, 1);
    const k = log * 4 + (size - base) / quarter;
    return @min(k, large_buckets - 1);
}

/// The fewest bytes of freed large blocks a heap keeps, whatever it has
/// held before (`keepBound`).
const keep_large: usize = 16 << 20;

/// The smallest block a large request takes: a freed piece smaller than
/// this is given back to the system.
fn minLarge() usize {
    return largeSize(max_small + 1);
}

/// A large block at least this long that no kept block fits grows by
/// moving its pages (`mremap`, Linux), not by copying them into new
/// ones, which the system would fault in afresh (`remap`).
const move_large: usize = 64 << 10;

/// The most bytes of freed large blocks a heap keeps: as many as leave
/// what it holds in large blocks, handed out and kept, within its
/// settled peak and `keep_large` more. A growth maps the new block, mostly
/// untouched, before it frees the old one, whose pages are resident;
/// the peak, counted only after a free, leaves that moment out, so the
/// old block is kept only within `keep_large`. A table built and dropped
/// counts its whole size, since its last growth's free leaves it handed
/// out: a program that builds and drops its tables again and again takes
/// their pages from its own. A free or a reuse leaves what the heap holds
/// as it was, so only new pages can pass the bound (`trimKept`); while
/// they take it past its settled peak, it keeps no more than
/// `keep_large`.
fn keepBound(h: *const Heap) usize {
    return (h.large_peak -| h.large_live) + keep_large;
}

fn allocLarge(h: *Heap, len: usize) ?[*]u8 {
    return allocLargeFrom(h, len, 8, null);
}

/// `allocLarge`, of a block aligned to `alignment`, at most a system
/// page (every caller refuses more), and whether the block was mapped
/// afresh, or is a span of units never handed out, so
/// all zero. A free span taken again, or a block kept, resident or cold,
/// holds old bytes in at least its first page.
inline fn allocLargeFrom(h: *Heap, len: usize, alignment: usize, mapped: ?*bool) ?[*]u8 {
    mustOwn(h);
    invariant(alignment <= std.heap.pageSize());
    const units = largeSize(len);
    // A block under `span_max` is a span: a free one of this heap's whose
    // pages are resident, else such a one of another heap's, else one of
    // this heap's whose pages fault in again, else a new one. A span is
    // aligned to `span_unit`, so a block aligned past it, as to the Mac's
    // 16 KiB page, is a mapping, as is one the region has no room for.
    const n = if (units < span_max and alignment <= span_unit) spanUnits(units) else 0;
    const size = mappedSize(len);
    if (n != 0) if (takeSpan(h, false, n)) |p| return @ptrFromInt(p);
    if (takeKept(&h.kept, size)) |p| {
        handedOut(h, size);
        return p;
    }
    if (n != 0) {
        if (stealSpan(h, n)) |p| return @ptrFromInt(p);
        if (takeSpan(h, true, n)) |p| {
            recommit(p, n * span_unit);
            return @ptrFromInt(p);
        }
    }
    if (takeKept(&h.cold, size)) |p| {
        recommit(@intFromPtr(p), size);
        handedOut(h, size);
        return p;
    }
    if (n != 0) if (carveSpan(h, n)) |p| {
        if (mapped) |f| f.* = true;
        h.took(n * span_unit);
        _ = coolSpans(h, false, null);
        prefault(h, p, likelyFilled(units - units / 4));
        return @ptrFromInt(p);
    };
    const got = mapLarge(size) orelse return null;
    if (mapped) |f| f.* = true;
    if (size >= huge_page) _ = ask(got, size, .huge);
    h.took(size);
    handedOut(h, size);
    trimKept(h);
    prefault(h, got, likelyFilled(size - size / 4));
    return @ptrFromInt(got);
}

/// A large block of at least this many bytes is a mapping of its own,
/// not a span (`span_max`), mapped on Linux aligned to `huge_page`, and
/// so is a block grown to it by `mremap`, so all of it is whole huge
/// pages. Every new segment, span segment, and mapping of `huge_page`
/// or more asks for huge pages (`ask`): its pages fault in 2 MiB at a
/// time, a trap and a TLB entry each. On Trig (supabase-studio, pup)
/// that is 3.3% faster with one checker and 4.9% with four, with 41 to
/// 67% fewer cycles walking page tables and 36 to 58% fewer faults, and
/// peak memory 2.5 to 3.4% higher on a large project and 6 to 8% on a
/// tiny one, as a huge page commits 2 MiB of a List's room or of a
/// segment's pages not yet written.
const huge_large: usize = 16 << 20;

/// A transparent huge page on Linux.
const huge_page: usize = 2 << 20;

/// `size` new bytes from the system: on Linux, from `huge_large`,
/// aligned to `huge_page` (as the system often maps them already).
fn mapLarge(size: usize) ?usize {
    const got = mapPages(size) orelse return null;
    if (builtin.os.tag != .linux or size < huge_large or got % huge_page == 0) return got;
    unmapLarge(got, size);
    const raw = mapPages(size + huge_page) orelse return null;
    const p = std.mem.alignForward(usize, raw, huge_page);
    if (p > raw) unmapLarge(raw, p - raw);
    unmapLarge(p + size, raw + huge_page - p);
    return p;
}

fn mapPages(size: usize) ?usize {
    if (builtin.is_test) calls_for_test.mmap += 1;
    const got = std.posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0) catch return null;
    return @intFromPtr(got.ptr);
}

/// Tell Linux what the `len` bytes at `p` want, huge pages or small ones,
/// as the system's mode asks (`adviceFor`). Under `madvise`, a range that
/// wants huge pages asks for them (`MADV_HUGEPAGE`) while the system has
/// free 2 MiB blocks for them and `huge_floor` more (`hugeFreeFor`); a
/// new segment, span segment, or large block asks just before its first
/// pages fault, so the count is current when it needs the blocks; a range
/// of the segments' region that asked keeps the advice until a reading
/// finds the blocks gone (`withdrawHuge`). Under
/// `always`, a range that wants small pages says so (`MADV_NOHUGEPAGE`).
/// A system that cannot leaves them as they are. It gives whether the
/// range gets huge pages: it asked for them, or wants them where every
/// range gets them unasked.
fn ask(p: usize, len: usize, want: Want) bool {
    if (builtin.os.tag != .linux) return false;
    const linux = std.os.linux;
    const mode = thpMode();
    const advice: u32 = switch (adviceFor(mode, want)) {
        .nothing => return want == .huge and mode.by_default and !mode.off,
        .huge => linux.MADV.HUGEPAGE,
        .huge_if_free => if (hugeFreeFor((len + huge_page - 1) / huge_page)) linux.MADV.HUGEPAGE else return false,
        .small => linux.MADV.NOHUGEPAGE,
    };
    const at: [*]align(std.heap.page_size_min) u8 = @ptrFromInt(p);
    std.posix.madvise(at, len, advice) catch return false;
    if (advice != linux.MADV.HUGEPAGE) return false;
    askedHuge();
    return true;
}

/// Ask that the `len` bytes at `p` get small pages, where the system
/// would give huge ones unasked (`enabled=always`): a fiber's stack, of
/// which a sleeping task touches a page or two, would otherwise take a
/// 2 MiB page on its first touch.
pub fn keepSmall(p: usize, len: usize) void {
    _ = ask(p, len, .small);
}

/// What Rig wants of a range: huge pages (`huge`), as a segment, a span
/// segment, a large block of 2 MiB or more, and a Table past its first
/// 2 MiB want, or small pages (`small`), as a Table's first 2 MiB and a
/// task's stack want.
const Want = enum { huge, small };

/// What a range asks of Linux: nothing, huge pages, huge pages only
/// while free 2 MiB blocks are there for them (`hugeFreeFor`,
/// `hugeFree`), or small pages.
const Advice = enum { nothing, huge, huge_if_free, small };

/// How Linux gives transparent huge pages of 2 MiB, by
/// /sys/kernel/mm/transparent_hugepage/`enabled`,
/// `hugepages-2048kB/enabled`, and `defrag` (`thpModeOf`), read once
/// (`thpMode`).
const Thp = packed struct(u8) {
    /// `enabled` is `never`: no range gets huge pages.
    off: bool = false,
    /// `enabled` is `always`: a range that asks for nothing gets huge
    /// pages, a fault taking a free 2 MiB block if there is one and
    /// compacting for one only under `defrag` `always`.
    by_default: bool = false,
    /// `defrag` is `madvise`, `defer+madvise`, or `always`: a fault in a
    /// range that asked for huge pages and finds no free 2 MiB block
    /// compacts memory to make one, in the fault. Under `defer` and
    /// `never` no fault compacts, whatever its range asked.
    advice_stalls: bool = true,
    /// Set in every mode read, so a mode is never 0, `thp_mode`'s unread.
    read: bool = true,
    _: u4 = 0,
};

/// What a range that wants `want` asks under `mode`:
///
/// - `enabled=never`: nothing, and /proc/buddyinfo is never read.
/// - `enabled=madvise` (pup's): a range that
///   wants huge pages asks for them, while free blocks are there where a
///   fault that finds none would compact (`advice_stalls`), and with no
///   test where none does; one that wants small pages asks for nothing,
///   as it already has them.
/// - `enabled=always` (the kernel's own default):
///   a range that wants huge pages asks for nothing, as it gets them
///   unasked, and asking would only make its faults compact (`defrag`
///   `madvise` or `defer+madvise`) or compact harder (`always`); one that
///   wants small pages says so.
/// - A mode that cannot be read is taken for `madvise`, with `defrag`
///   `madvise`, as the test is then what keeps a fault from compacting.
fn adviceFor(mode: Thp, want: Want) Advice {
    if (mode.off) return .nothing;
    return switch (want) {
        .huge => if (mode.by_default) .nothing else if (mode.advice_stalls) .huge_if_free else .huge,
        .small => if (mode.by_default) .small else .nothing,
    };
}

/// The mode of the files `enabled`, `hugepages-2048kB/enabled`, and
/// `defrag` say, each the word in brackets among those it lists
/// (`always [madvise] never`). The second, where Linux has it (6.8 and
/// later), is the mode of 2 MiB pages, unless it is `inherit`, the first's.
/// A file that names none is taken as `madvise`.
fn thpModeOf(enabled: []const u8, enabled_2m: []const u8, defrag: []const u8) Thp {
    const own = chosenWord(enabled_2m);
    const e = if (own.len == 0 or std.mem.eql(u8, own, "inherit")) chosenWord(enabled) else own;
    const d = chosenWord(defrag);
    return .{
        .off = std.mem.eql(u8, e, "never"),
        .by_default = std.mem.eql(u8, e, "always"),
        .advice_stalls = !(std.mem.eql(u8, d, "defer") or std.mem.eql(u8, d, "never")),
    };
}

/// The word in brackets in `text`, or "" if it has none.
fn chosenWord(text: []const u8) []const u8 {
    const open = std.mem.indexOfScalar(u8, text, '[') orelse return "";
    const close = std.mem.indexOfScalarPos(u8, text, open, ']') orelse return "";
    return text[open + 1 .. close];
}

/// The system's mode for transparent huge pages, read on the first
/// request for huge or small pages (`readThpMode`), as it is a setting of
/// the host, changed by its administrator, not by the load. 0 unread.
var thp_mode_var: std.atomic.Value(u8) = .init(0);
const thp_mode = split.cell(&thp_mode_var, "alloc.thp_mode");

fn thpMode() Thp {
    const m = thp_mode.load(.monotonic);
    if (m != 0) return @bitCast(m);
    return readThpMode();
}

/// Read the mode from /sys. Threads that read it at once read the same.
noinline fn readThpMode() Thp {
    @branchHint(.cold);
    var enabled: [128]u8 = undefined;
    var enabled_2m: [128]u8 = undefined;
    var defrag: [128]u8 = undefined;
    const mode = thpModeOf(
        readSmallFile("/sys/kernel/mm/transparent_hugepage/enabled", &enabled),
        readSmallFile("/sys/kernel/mm/transparent_hugepage/hugepages-2048kB/enabled", &enabled_2m),
        readSmallFile("/sys/kernel/mm/transparent_hugepage/defrag", &defrag),
    );
    thp_mode.store(@bitCast(mode), .monotonic);
    return mode;
}

/// Under the mode of `enabled` and `defrag` from now (a test's).
fn useThpForTest(enabled: []const u8, defrag: []const u8) void {
    thp_mode.store(@bitCast(thpModeOf(enabled, "", defrag)), .monotonic);
}

/// What a file of /proc or /sys reads, as much as fits `buf`; "" if it
/// cannot be read. Such a file reads as empty to a reader that trusts
/// its size, so it is read to its end.
fn readSmallFile(path: [*:0]const u8, buf: []u8) []const u8 {
    if (builtin.os.tag != .linux) return "";
    const linux = std.os.linux;
    const rc = linux.openat(linux.AT.FDCWD, path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (@as(isize, @bitCast(rc)) < 0) return "";
    const fd: linux.fd_t = @intCast(rc);
    defer _ = linux.close(fd);
    var len: usize = 0;
    while (len < buf.len) {
        const r: isize = @bitCast(linux.read(fd, buf[len..].ptr, buf.len - len));
        if (r < 0) return "";
        if (r == 0) break;
        len += @intCast(r);
    }
    return buf[0..len];
}

/// The free blocks of 2 MiB or more that Linux must have, more than
/// this many, before a reserved Table asks it for huge pages for all of
/// its reservation (`hugeFree`), which it then grows into over the whole
/// run: about what one program takes for itself (Trig 76 on ts-pattern, 15 on zod3), so a
/// program that asks finds free blocks for its faults rather than
/// compacting in them. A quiet host idles above it (pup at about 90 to
/// 140), where asking does not stall; a spare of 128, within that idle
/// level, shut the test for most of Trig's runs there, as a run's own
/// huge pages drain the count, and this spare runs ts-pattern 5.8%
/// faster than it.
/// Below it, with memory fragmented and 35 to 65 free, Trig on
/// ts-pattern asking at a spare of 32 compacted in 17 of 20 runs and ran
/// more than 5% slower than with no huge pages in 8 (up to 70%), and at
/// 16 ran 34% slower by the median, where at 64 it asked for none
/// (docs/history/records/2026-10/perf-stage/thp-spare.md).
const huge_spare: usize = 64;

/// The free blocks of 2 MiB or more that a new segment or large block
/// leaves when it asks for huge pages (`hugeFreeFor`). It asks moments
/// before its pages fault, so it needs only its own blocks free, and
/// this many more for other programs that take them meanwhile. Where
/// the Tables' spare of 64 shut the gate (12 to 17 free blocks on pup),
/// segments asking at this floor ran Trig's zod3 2.6% faster and the
/// small projects 3.2 to 5.4%, level when memory was quiet, with no
/// compaction stall (docs/history/records/2026-10/perf-stage/
/// table-huge.md). A reading of this many or fewer, at which no range
/// may ask, withdraws the advice of those that did (`withdrawHuge`):
/// their faults would soon find no free block. A floor as high as the
/// Tables' spare would withdraw it from the segments that ask, as
/// measured, with 12 to 17 free.
const huge_floor: usize = 8;

/// Whether Linux has more than `huge_spare` free blocks of 2 MiB or more
/// (`/proc/buddyinfo`), the test a Table's `reserve` in `table.zig` makes
/// before it asks for huge pages. Under the
/// default `defrag` setting, `madvise`, a fault in a range that asked for
/// huge pages finds a free 2 MiB block or compacts memory to make one, in
/// the fault; with none free the compaction mostly fails, a fault costs
/// 2 to 60 times a small page's, and Trig ran 34 to 41% slower than with
/// no huge pages (docs/history/records/2026-10/perf-stage/
/// thp-fragmented.md).
///
/// A reading taken in the last `reading_life` answers it (`keptReading`),
/// so the burst of Tables a program makes at once, 43 for each of Trig's
/// checkers, reads the file once. A kept reading may open the gate: a
/// Table takes no block as it is reserved, only as it is later written,
/// over the whole run, and `huge_spare` is there for what memory gives
/// up meanwhile; a reading a few milliseconds older adds nothing to that.
/// Where memory gives up more, a later reading at `huge_floor` withdraws
/// the advice (`withdrawHuge`).
///
/// Where no fault compacts (`defrag` `defer` or `never`) it holds with no
/// reading, and where asking is not how a range gets huge pages
/// (`enabled` `always` or `never`) it does not hold (`adviceFor`).
pub fn hugeFree() bool {
    if (builtin.os.tag != .linux) return false;
    return switch (adviceFor(thpMode(), .huge)) {
        .huge => true,
        .huge_if_free => (keptReading() orelse readNow()) > huge_spare,
        .nothing, .small => false,
    };
}

/// Whether Linux has free blocks of 2 MiB or more for `need` huge pages
/// and `huge_floor` more: the test a new segment or large block makes
/// before it asks (`ask`). Its blocks are taken moments later, as
/// its pages fault, so only a reading taken now may say yes; a kept one
/// may say no, which costs at most huge pages missed, never a stall. A
/// yes takes its `need` from the reading kept.
fn hugeFreeFor(need: usize) bool {
    if (builtin.os.tag != .linux) return false;
    if (keptReading()) |blocks| if (blocks < need + huge_floor) return false;
    if (readNow() < need + huge_floor) return false;
    spendReading(need);
    return true;
}

/// How long a reading of /proc/buddyinfo answers the gates: a few
/// milliseconds, the span of a burst of Tables (Trig's checkers make 43
/// each in about one), short beside the seconds a Table is written over.
const reading_life_ns: u64 = 4 * std.time.ns_per_ms;

/// The reading kept: the low 40 bits of the monotonic clock in units of
/// 2^16 ns (about 65 microseconds) in the top 40 bits, which wrap every
/// 2^56 ns, two years, so an age is taken in 40 bits (`time_mask`); the
/// node whose blocks it counted, or `every_node`, in the next 8; its free
/// blocks, at most `count_max` (65,535, 128 GiB of them, far past every
/// test, which a reading taken now answers uncapped), in the low 16; or
/// 0, none. One word, so a thread never pairs one reading's time with
/// another's count.
var kept_reading_var: std.atomic.Value(u64) = .init(0);
const kept_reading = split.cell(&kept_reading_var, "alloc.kept_reading");
const count_bits = 16;
const node_bits = 8;
const time_shift = count_bits + node_bits;
const count_max: u64 = (1 << count_bits) - 1;
const node_mask: u64 = (1 << node_bits) - 1;
const time_mask: u64 = (1 << (64 - time_shift)) - 1;
/// The node of a reading that counted every node's blocks, as one of a
/// host with one node does: it answers a thread on any.
const every_node: u64 = node_mask;

/// The monotonic clock in units of 2^16 ns, through the vDSO: tens of
/// nanoseconds, where a reading costs microseconds. 0 if it fails.
fn clockUnits() u64 {
    if (comptime builtin.is_test) if (clock_for_test) |ns| return ns >> 16;
    var ts: std.os.linux.timespec = undefined;
    if (std.os.linux.clock_gettime(.MONOTONIC, &ts) != 0) return 0;
    const ns = @as(u64, @intCast(ts.sec)) *% std.time.ns_per_s +% @as(u64, @intCast(ts.nsec));
    return ns >> 16;
}

/// The free blocks of the reading kept, if it was taken in the last
/// `reading_life_ns`, of every node or of the asking thread's.
fn keptReading() ?usize {
    const k = kept_reading.load(.monotonic);
    if (k == 0) return null;
    const now = clockUnits();
    if (now == 0 or (now -% (k >> time_shift)) & time_mask >= reading_life_ns >> 16) return null;
    const node = (k >> count_bits) & node_mask;
    if (node != every_node and node != (thisNode() orelse every_node)) return null;
    return @intCast(k & count_max);
}

/// Read /proc/buddyinfo, keep the reading, and give its free blocks. A
/// reading of `huge_floor` blocks or fewer, at which no range may ask,
/// withdraws the advice of the ranges that asked (`withdrawHuge`).
fn readNow() usize {
    const r = freeHugeNow();
    const now = clockUnits();
    if (now != 0 and r.node <= every_node) kept_reading.store(now << time_shift | r.node << count_bits | @min(r.blocks, count_max), .monotonic);
    if (r.blocks <= huge_floor and huge_asked.load(.monotonic)) withdrawHuge();
    return r.blocks;
}

/// Whether any range has asked for huge pages since the advice was last
/// withdrawn (`withdrawHuge`). Set just after a range's advice is given
/// (`askedHuge`), so a withdrawal that finds it clear comes after no
/// advice it would miss: advice given meanwhile sets it again, for the
/// next.
var huge_asked_var: std.atomic.Value(bool) = .init(false);
const huge_asked = split.cell(&huge_asked_var, "alloc.huge_asked");

/// A range has just asked for huge pages (`huge_asked`).
fn askedHuge() void {
    huge_asked.store(true, .release);
}

/// Withdraw the advice for huge pages (`MADV_NOHUGEPAGE`) of every range
/// that asked since the last withdrawal, as a reading shows `huge_floor`
/// free 2 MiB blocks or fewer: a range's advice lasts its life, and a
/// fault in an advised range that finds no free block compacts memory,
/// in the fault. Tables ask as they are reserved and are written over
/// the whole run, and a span segment is carved over seconds, so with the
/// advice alone gated, on a host whose free blocks run out as the
/// program grows (pup, Trig's mikro-orm at two checkers), their faults
/// compact for seconds after the blocks are gone: 0.95 s in the kernel
/// where a host with blocks to spare spends 0.14, 10 to 15% slower.
/// Huge pages already faulted
/// in stay, as the advice does not split them; the rest of each range
/// faults small pages. Nothing asks again until a reading has blocks
/// for it (`hugeFreeFor`, `hugeFree`), and its advice is withdrawn at
/// the next reading at the floor, once.
///
/// It advises the segments' region and each Tables region whole but for
/// their holes (`exitRanges`), so it keeps no list of the ranges that
/// asked, and a Table given back needs no care: the ranges that never
/// asked, a Table's first 2 MiB among them, have small pages already,
/// which the advice keeps. A region of kept Tables (`table_region_kept`)
/// is left as it is: none of its ranges asked, and the advice would
/// refuse the keeper's collapses, which a reading at the floor already
/// stops (`collapseFree`). One batch (`Batch`), a few calls, as a region
/// is past what one `process_madvise` takes. The regions are read under
/// `tables_lock`, and advised after it. A large block mapped on its
/// own, and a segment or Table mapped on its own where the regions have
/// no room, lie outside them and keep their advice. Only under `madvise`
/// with a `defrag` that compacts (`adviceFor`'s `huge_if_free`), the one
/// mode that reads /proc/buddyinfo.
noinline fn withdrawHuge() void {
    @branchHint(.cold);
    if (builtin.os.tag != .linux) return;
    if (builtin.is_test and !withdraws_for_test) return;
    if (!huge_asked.swap(false, .acq_rel)) return;
    if (builtin.is_test) withdrawals_for_test += 1;
    var out: [exit_ranges_max]Range = undefined;
    var asked: [exit_ranges_max]Range = undefined;
    var n: usize = 0;
    tables_lock.lock();
    for (exitRanges(&out).ranges) |r| if (!regionKept(r.start)) {
        asked[n] = r;
        n += 1;
    };
    tables_lock.unlock();
    var b: Batch = .{ .advice = std.os.linux.MADV.NOHUGEPAGE };
    for (asked[0..n]) |r| _ = b.add(r.start - 1, r.len + 1);
    b.flush();
}

/// Test only: whether a reading withdraws advice, which the tests of
/// what asks leave off, as it changes the advice of every test's ranges;
/// and how many times it has. Never in a split build, so plain variables.
var withdraws_for_test: bool = false;
var withdrawals_for_test: usize = 0;

/// Take `need` blocks from the reading kept, as a range that asked for
/// them is about to fault them in.
fn spendReading(need: usize) void {
    var k = kept_reading.load(.monotonic);
    while (k != 0) {
        const left = (k & count_max) -| need;
        k = kept_reading.cmpxchgWeak(k, (k & ~count_max) | left, .monotonic, .monotonic) orelse return;
    }
}

/// A reading's free blocks, and the node they are of: `every_node` for
/// all, and past it for a node too high to keep a reading for.
const Reading = struct { blocks: usize, node: u64 };

/// The free blocks of 2 MiB or more Linux has now (`/proc/buddyinfo`)
/// on the asking thread's node, read once for each new segment, new
/// large block of `huge_large`, and burst of reserved Tables
/// (`keptReading`). A host of one node is not asked which node the
/// thread is on. A file that cannot be read counts none, so nothing
/// asks.
noinline fn freeHugeNow() Reading {
    @branchHint(.cold);
    if (builtin.os.tag != .linux) return .{ .blocks = 0, .node = every_node };
    // A line per zone of each node, about 100 bytes: a host of 10 nodes
    // fits. A reading cut short counts fewer blocks, never more: one that
    // fills the buffer may have lost the asking node's lines, which then
    // count none (`freeHugeBlocks`).
    var buf: [4096]u8 = undefined;
    const text = text: {
        if (comptime builtin.is_test) {
            buddyinfo_reads += 1;
            if (buddyinfo_for_test) |text| break :text text;
        }
        break :text readSmallFile("/proc/buddyinfo", &buf);
    };
    const node: ?usize = if (oneNode(text)) null else thisNode();
    const tag: u64 = if (node) |n| (if (n < every_node) n else every_node + 1) else every_node;
    return .{ .blocks = freeHugeBlocks(text, node, text.len < buf.len), .node = tag };
}

/// The NUMA node of the CPU the thread runs on (`getcpu`), or null if
/// Linux does not say.
fn thisNode() ?usize {
    if (comptime builtin.is_test) if (node_for_test) |n| return n;
    if (builtin.os.tag != .linux) return null;
    // Linux writes an `unsigned int` for each, where Zig's `getcpu`
    // names a `usize`.
    var cpu: u32 = 0;
    var node: u32 = 0;
    const rc: isize = @bitCast(std.os.linux.syscall2(.getcpu, @intFromPtr(&cpu), @intFromPtr(&node)));
    if (rc < 0) return null;
    return node;
}

/// What a test reads in place of /proc/buddyinfo, the readings it has
/// made, the clock it sees, in nanoseconds, and the node it runs on.
/// Test only, so never in a split build, and plain variables rather than
/// cells.
var buddyinfo_for_test: ?[]const u8 = null;
var buddyinfo_reads: usize = 0;
var clock_for_test: ?u64 = null;
var node_for_test: ?usize = null;

/// Read `text` in place of /proc/buddyinfo from now, with no reading
/// kept, under `madvise` for huge pages with `defrag` `madvise`, pup's
/// mode, where the reading is what each request asks; and with null,
/// read the files again, the system's own.
fn useBuddyinfoForTest(text: ?[]const u8) void {
    buddyinfo_for_test = text;
    kept_reading.store(0, .monotonic);
    node_for_test = null;
    if (text != null) useThpForTest("always [madvise] never", "always defer defer+madvise [madvise] never") else thp_mode.store(0, .monotonic);
}

/// The free blocks of 2 MiB in a reading of /proc/buddyinfo: each line
/// is `Node N, zone NAME` and a count of free blocks for each order from
/// 0 (4 KiB); a block of order 9 is 2 MiB and one of order 9 + k holds
/// 2^k of them. The `DMA` zone's are left out, as no user page is taken
/// from it. Only the lines of `node` count, as a fault takes its huge
/// page from the node of the thread that faults, and compacts there
/// before it looks at another; every node's count where `node` is null,
/// or has no lines in a `whole` reading, a node with no memory of its
/// own, whose faults take another's. A reading that may have been cut
/// short with no line of `node` counts none.
fn freeHugeBlocks(text: []const u8, node: ?usize, whole: bool) usize {
    var all: usize = 0;
    var mine: usize = 0;
    var seen = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const ours = node != null and nodeOf(line) == node;
        seen = seen or ours;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        // The four words before the counts.
        var order: isize = -4;
        while (words.next()) |w| : (order += 1) {
            if (order == -1 and std.mem.eql(u8, w, "DMA")) break;
            if (order < 9) continue;
            const c = std.fmt.parseUnsigned(usize, w, 10) catch break;
            const blocks = std.math.shlExact(usize, c, @intCast(order - 9)) catch std.math.maxInt(usize);
            all +|= blocks;
            if (ours) mine +|= blocks;
        }
    }
    return if (seen) mine else if (node == null or whole) all else 0;
}

/// The node a line of /proc/buddyinfo is of (`Node N, zone ...`).
fn nodeOf(line: []const u8) ?usize {
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    if (!std.mem.eql(u8, words.next() orelse return null, "Node")) return null;
    return std.fmt.parseUnsigned(usize, std.mem.trimEnd(u8, words.next() orelse return null, ","), 10) catch null;
}

/// Whether every line of a reading of /proc/buddyinfo is of one node.
fn oneNode(text: []const u8) bool {
    var first: ?usize = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const n = nodeOf(line) orelse continue;
        if (first == null) first = n else if (first != n) return false;
    }
    return true;
}

/// `size` more bytes of large blocks handed out. The settled peak is
/// raised by a free (`freeLarge`), not here, so a block handed out
/// before the one it replaces is freed does not count twice.
fn handedOut(h: *Heap, size: usize) void {
    h.large_live += size;
}

/// A kept block of `k` for `size` bytes, best fit by bucket: the first
/// of the lowest bucket from `size`'s that holds one at least `size`
/// long. What it holds past `size` is kept on its own, in `k`.
fn takeKept(k: *Kept, size: usize) ?[*]u8 {
    var j = nextHeld(k, largeBucket(size));
    while (j) |b| : (j = nextHeld(k, b + 1)) {
        const f = unkeep(k, b, size) orelse continue;
        const p = @intFromPtr(f);
        const len = f.len;
        if (len > size) keepPiece(k, p + size, len - size);
        return @ptrFromInt(p);
    }
    return null;
}

/// Take from bucket `j` of `k` its first kept block at least `len` long.
fn unkeep(k: *Kept, j: usize, len: usize) ?*LargeFree {
    var at = &k.large[j];
    while (at.*) |f| : (at = &f.next) {
        if (f.len < len) continue;
        at.* = f.next;
        if (k.large[j] == null) k.held[j / 64] &= ~(@as(u64, 1) << @intCast(j % 64));
        k.bytes -= f.len;
        return f;
    }
    return null;
}

/// The lowest bucket of `k` from `from` that holds a kept block, or null.
fn nextHeld(k: *const Kept, from: usize) ?usize {
    var w = from / 64;
    if (w >= large_words) return null;
    var bits = k.held[w] & (~@as(u64, 0) << @intCast(from % 64));
    while (true) {
        if (bits != 0) return w * 64 + @ctz(bits);
        w += 1;
        if (w >= large_words) return null;
        bits = k.held[w];
    }
}

/// The highest bucket of `k` that holds a kept block, or null.
fn lastHeld(k: *const Kept) ?usize {
    var w: usize = large_words;
    while (w > 0) {
        w -= 1;
        const bits = k.held[w];
        if (bits != 0) return w * 64 + 63 - @clz(bits);
    }
    return null;
}

/// Keep the `len` bytes at `p` in `k`, or give them back to the system
/// if no large request could take them.
fn keepPiece(k: *Kept, p: usize, len: usize) void {
    if (len < minLarge()) return unmapLarge(p, len);
    const f: *LargeFree = @ptrFromInt(p);
    const b = largeBucket(len);
    f.* = .{ .next = k.large[b], .len = len };
    k.large[b] = f;
    k.held[b / 64] |= @as(u64, 1) << @intCast(b % 64);
    k.bytes += len;
}

/// The bytes of freed large blocks `h` keeps, resident and cold.
fn heldLarge(h: *const Heap) usize {
    return h.kept.bytes + h.cold.bytes;
}

/// Give kept blocks back to the system until the heap keeps no more
/// than `keepBound`, after it has taken new pages for a block no kept
/// one fitted: its cold blocks first, whose pages are already given
/// back, then its resident ones; of each, the smallest block that alone
/// brings it within the bound, or else the largest, and again. So the
/// heap keeps its largest blocks, a program's tables built again, which
/// cost the most pages to fault in afresh.
fn trimKept(h: *Heap) void {
    trimFrom(h, &h.cold);
    trimFrom(h, &h.kept);
}

fn trimFrom(h: *Heap, k: *Kept) void {
    while (heldLarge(h) > keepBound(h)) {
        const over = heldLarge(h) - keepBound(h);
        var j = nextHeld(k, largeBucket(over));
        const f = while (j) |b| : (j = nextHeld(k, b + 1)) {
            if (unkeep(k, b, over)) |f| break f;
        } else unkeep(k, lastHeld(k) orelse return, 0).?;
        unmapLarge(@intFromPtr(f), f.len);
    }
}

fn unmapLarge(p: usize, len: usize) void {
    if (builtin.is_test) calls_for_test.munmap += 1;
    std.posix.munmap(@as([*]align(std.heap.page_size_min) u8, @ptrFromInt(p))[0..len]);
}

fn freeLarge(h: *Heap, p: [*]u8, len: usize) void {
    mustOwn(h);
    if (isSpan(@intFromPtr(p))) return freeSpan(h, @intFromPtr(p), largeSize(len));
    const size = mappedSize(len);
    // A block another heap handed out, freed here, counts against this
    // heap's bound as a new one would. What stays handed out after the
    // free is the settled peak's measure.
    h.large_live -|= size;
    h.large_peak = @max(h.large_peak, h.large_live);
    if (heldLarge(h) + size > keepBound(h)) return unmapLarge(@intFromPtr(p), size);
    // A heap that does not do much of the work keeps `keep_resident`
    // bytes resident, and the rest by address only.
    if (faultsAhead(h) or h.kept.bytes + size <= keep_resident) return keepPiece(&h.kept, @intFromPtr(p), size);
    _ = decommit(@intFromPtr(p), size);
    keepPiece(&h.cold, @intFromPtr(p), size);
}

// -----------------------------------------------------------------------------
// Spans
// -----------------------------------------------------------------------------

/// A large block under this many bytes is a span of its heap's span
/// segment, wherever the segments' region has room; one of this many or
/// more is a mapping of its own (`mapLarge`).
const span_max: usize = huge_large;

/// A span segment: `span_segment_size` bytes of the segments' region,
/// aligned to their size, so a span's segment is its address rounded
/// down. Its first `page_size` bytes hold its header, and the rest is
/// handed out in runs of `span_unit` bytes, a large block's length
/// rounded up to them (`largeSize`): a system page on Linux, and a
/// quarter of one on the Mac, where spans beside each other share a
/// page. In units of 16 KiB, with lengths rounded to four buckets a
/// doubling, Trig held 63 MiB of rounding in small and large blocks on
/// supabase-studio; in units of 4 KiB it holds 24 MiB less, and its peak
/// memory on the Mac is 15 MiB lower.
const span_segment_size: usize = 32 << 20;
const span_unit: usize = 4 << 10;
const span_units = span_segment_size / span_unit;
/// The units of a segment's header.
const span_first = page_size / span_unit;

/// A span segment's header. Every field is read and written under its
/// heap's `Spans.lock`, but `heap`, which never changes.
const SpanSegment = struct {
    /// The heap that made the segment, which keeps its free spans.
    heap: *Heap,
    /// The units handed out so far, the header's among them: those past
    /// them were never written, so they read zero.
    used: usize,
    /// For each span below `used`, handed out or free, at its first unit
    /// and at its last: how many units it is long, and for a free one
    /// `tag_free`, with `tag_cold` when its pages are with the system.
    /// So a span freed finds the spans beside it, and joins those free
    /// as it is.
    tags: [span_units]u16,
};

const tag_free: u16 = 1 << 15;
const tag_cold: u16 = 1 << 14;
const tag_len: u16 = tag_cold - 1;

comptime {
    std.debug.assert(@sizeOf(SpanSegment) <= page_size);
    std.debug.assert(span_units <= tag_len);
    std.debug.assert(page_size % span_unit == 0);
}

/// A free span, in a list of its bin: its links at its start.
const SpanFree = struct { next: ?*SpanFree, prev: ?*SpanFree };

/// Free spans by length: a bin for each of 1 to 7 units, then four per
/// doubling, each span at least its bin's length; which bins hold any, a
/// bit each, which a heap that looks for a span to take reads before it
/// takes the lock; and how many bytes they hold.
const SpanBins = struct {
    list: [span_bins]?*SpanFree = @splat(null),
    held: std.atomic.Value(u64) = .init(0),
    bytes: usize = 0,
};
const span_bins = 48;

/// A heap's spans. A span may be freed, grown, or taken by a thread
/// other than its heap's, so all of this is read and written under
/// `lock`, which no system call is made under.
const Spans = struct {
    lock: SpinLock = .{},
    /// The segment new spans are carved from.
    segment: ?*SpanSegment = null,
    /// Its free spans whose pages are resident, and those whose pages
    /// were given back to the system (`decommit`) or never touched.
    warm: SpanBins = .{},
    cold: SpanBins = .{},
    /// The bytes of its spans handed out, and the most they have been
    /// just after a free (`spanBound`).
    live: usize = 0,
    peak: usize = 0,
};

/// The bin of a span of `n` units: the highest whose length is `n` or
/// less.
fn spanBin(n: usize) usize {
    if (n < 8) return n - 1;
    const log: usize = std.math.log2_int(usize, n);
    return 7 + (log - 3) * 4 + ((n - (@as(usize, 1) << @intCast(log))) >> @intCast(log - 2));
}

comptime {
    std.debug.assert(spanBin(span_units) < span_bins);
}

/// The units a large block of `size` bytes takes.
inline fn spanUnits(size: usize) usize {
    return (size + span_unit - 1) / span_unit;
}

/// Whether `p`, a large block, is a span: it lies in the segments'
/// region, where no mapping of its own does.
inline fn isSpan(p: usize) bool {
    const end = region_end.*;
    return p < end and p >= end - region_size;
}

inline fn spanSegmentOf(p: usize) *SpanSegment {
    return @ptrFromInt(p & ~(span_segment_size - 1));
}

inline fn spanIndex(seg: *const SpanSegment, p: usize) usize {
    return (p - @intFromPtr(seg)) / span_unit;
}

inline fn spanAt(seg: *const SpanSegment, s: usize) usize {
    return @intFromPtr(seg) + s * span_unit;
}

/// The most bytes of free spans a heap keeps warm: as `keepBound`, of
/// its spans.
fn spanBound(sp: *const Spans) usize {
    return (sp.peak -| sp.live) + keep_large;
}

/// Put the free span of `n` units at `s` of `seg` in its bin, warm or
/// cold. Under the lock.
fn linkSpan(sp: *Spans, seg: *SpanSegment, s: usize, n: usize, cold: bool) void {
    const tag = @as(u16, @intCast(n)) | tag_free | (if (cold) tag_cold else 0);
    seg.tags[s] = tag;
    seg.tags[s + n - 1] = tag;
    const bins = if (cold) &sp.cold else &sp.warm;
    const b = spanBin(n);
    const f: *SpanFree = @ptrFromInt(spanAt(seg, s));
    f.* = .{ .next = bins.list[b], .prev = null };
    if (bins.list[b]) |head| head.prev = f;
    bins.list[b] = f;
    bins.held.store(bins.held.raw | @as(u64, 1) << @intCast(b), .monotonic);
    bins.bytes += n * span_unit;
}

/// Take the free span at `s` of `seg` out of its bin, and give its
/// length; its tags are the caller's to write. Under the lock.
fn unlinkSpan(sp: *Spans, seg: *SpanSegment, s: usize) usize {
    const tag = seg.tags[s];
    const n: usize = tag & tag_len;
    const bins = if (tag & tag_cold != 0) &sp.cold else &sp.warm;
    const b = spanBin(n);
    const f: *SpanFree = @ptrFromInt(spanAt(seg, s));
    if (f.prev) |p| p.next = f.next else bins.list[b] = f.next;
    if (f.next) |x| x.prev = f.prev;
    if (bins.list[b] == null) bins.held.store(bins.held.raw & ~(@as(u64, 1) << @intCast(b)), .monotonic);
    bins.bytes -= n * span_unit;
    return n;
}

/// The span of `n` units at `s` of `seg` is free, warm or cold: joined
/// with the free span on each side that is as it is, and put in its bin.
/// Warm and cold spans stay apart, so the bytes each bin holds are all
/// resident or all given back. Under the lock.
fn putSpan(sp: *Spans, seg: *SpanSegment, at: usize, len: usize, cold: bool) void {
    var s = at;
    var n = len;
    const mark = tag_free | (if (cold) tag_cold else 0);
    if (s + n < seg.used and seg.tags[s + n] & ~tag_len == mark) n += unlinkSpan(sp, seg, s + n);
    if (s > span_first and seg.tags[s - 1] & ~tag_len == mark) {
        const m: usize = seg.tags[s - 1] & tag_len;
        _ = unlinkSpan(sp, seg, s - m);
        s -= m;
        n += m;
    }
    linkSpan(sp, seg, s, n, cold);
}

/// The span of `n` units at `s` of `seg` is handed out. Under the lock.
fn handOutSpan(seg: *SpanSegment, s: usize, n: usize) void {
    seg.tags[s] = @intCast(n);
    seg.tags[s + n - 1] = @intCast(n);
}

/// The first free span of `bins` at least `n` units long, from the
/// lowest bin that holds one: best fit by bin. Under the lock.
fn findSpan(bins: *const SpanBins, n: usize) ?usize {
    var bits = bins.held.raw & (~@as(u64, 0) << @intCast(spanBin(n)));
    while (bits != 0) : (bits &= bits - 1) {
        var it = bins.list[@ctz(bits)];
        while (it) |f| : (it = f.next) {
            const p = @intFromPtr(f);
            const seg = spanSegmentOf(p);
            if (seg.tags[spanIndex(seg, p)] & tag_len >= n) return p;
        }
    }
    return null;
}

/// A span of `n` units from `o`'s free ones, warm or cold, for the
/// running thread, which need not be `o`'s: its first units, and the
/// rest stays free. Null when `o` has none that long.
fn takeSpan(o: *Heap, cold: bool, n: usize) ?usize {
    const sp = &o.spans;
    const bins = if (cold) &sp.cold else &sp.warm;
    if (bins.held.load(.monotonic) >> @intCast(spanBin(n)) == 0) return null;
    sp.lock.lock();
    defer sp.lock.unlock();
    const p = findSpan(bins, n) orelse return null;
    const seg = spanSegmentOf(p);
    const s = spanIndex(seg, p);
    const len = unlinkSpan(sp, seg, s);
    if (len > n) linkSpan(sp, seg, s + n, len - n, cold);
    handOutSpan(seg, s, n);
    sp.live += n * span_unit;
    return p;
}

/// A warm span of `n` units from another heap, one its thread freed or
/// was given back and has not taken again: its pages are resident, where
/// a cold span's or a new one's would fault in. It stays its heap's,
/// which takes it back when it is freed.
fn stealSpan(h: *Heap, n: usize) ?usize {
    if (builtin.is_test and !steals_for_test) return null;
    var it = all_heaps.load(.acquire);
    while (it) |d| : (it = d.all_next) {
        if (d == h) continue;
        if (takeSpan(d, false, n)) |p| return p;
    }
    return null;
}

/// Test only: whether this thread's heap takes other heaps' spans, which
/// a test of what one heap does leaves off.
threadlocal var steals_for_test: bool = false;

/// A span of `n` units never handed out before, so all zero, from the
/// end of `h`'s span segment or, when that has no room, of a new one,
/// the old one's rest then a free span. Null when the region has no
/// room for a segment.
fn carveSpan(h: *Heap, n: usize) ?usize {
    mustOwn(h);
    const sp = &h.spans;
    sp.lock.lock();
    if (sp.segment) |seg| if (seg.used + n <= span_units) {
        const s = seg.used;
        seg.used += n;
        handOutSpan(seg, s, n);
        sp.live += n * span_unit;
        sp.lock.unlock();
        _ = span_spare.fetchSub(n * span_unit, .monotonic);
        return spanAt(seg, s);
    };
    sp.lock.unlock();
    const seg = mapSpanSegment() orelse return null;
    // Huge pages, for all of it, as a segment of small blocks asks: a
    // span's room it has not filled commits up to 2 MiB with them.
    _ = ask(@intFromPtr(seg), span_segment_size, .huge);
    seg.heap = h;
    seg.used = span_first + n;
    handOutSpan(seg, span_first, n);
    _ = span_spare.fetchSub(page_size + n * span_unit, .monotonic);
    sp.lock.lock();
    if (sp.segment) |old| if (old.used < span_units) {
        const s = old.used;
        old.used = span_units;
        putSpan(sp, old, s, span_units - s, true);
    };
    sp.segment = seg;
    sp.live += n * span_unit;
    sp.lock.unlock();
    return spanAt(seg, span_first);
}

/// A span segment from the region, or null when it has no room for one
/// (`mapSegment`): what lies before it, up to its alignment, is left.
fn mapSpanSegment() ?*SpanSegment {
    if (region_next.load(.acquire) == 0) reserveRegion();
    var at = region_next.load(.monotonic);
    while (at > 1) {
        const start = std.mem.alignForward(usize, at, span_segment_size);
        if (start + span_segment_size > region_end.*) return null;
        at = region_next.cmpxchgWeak(at, start + span_segment_size, .monotonic, .monotonic) orelse {
            _ = span_spare.fetchAdd(start + span_segment_size - at, .monotonic);
            return @ptrFromInt(start);
        };
    }
    return null;
}

/// The bytes of the region below its next segment that span segments
/// took and no span has been carved from (`exitWork`).
var span_spare_var: std.atomic.Value(usize) = .init(0);
const span_spare = split.cell(&span_spare_var, "alloc.span_spare");

/// Give back the span of `size` bytes at `p`, on any thread, to the heap
/// whose segment holds it: warm while that heap's warm spans stay within
/// its bound (`spanBound`) and, when the running thread's heap `h` does
/// not fault in ahead, within `keep_resident`; else cold, its pages given
/// back to the system first (`decommit`), while it still reads as handed
/// out, so no thread takes it meanwhile.
fn freeSpan(h: *const Heap, p: usize, size: usize) void {
    const seg = spanSegmentOf(p);
    const sp = &seg.heap.spans;
    const s = spanIndex(seg, p);
    const n = spanUnits(size);
    const bytes = n * span_unit;
    const busy = faultsAhead(h);
    sp.lock.lock();
    if (check_owner and seg.tags[s] != n) {
        sp.lock.unlock();
        spanLost();
    }
    sp.live -|= bytes;
    sp.peak = @max(sp.peak, sp.live);
    const after = sp.warm.bytes + bytes;
    if (after <= spanBound(sp) and (busy or after <= keep_resident)) {
        putSpan(sp, seg, s, n, false);
        sp.lock.unlock();
        return;
    }
    sp.lock.unlock();
    _ = decommit(p, bytes);
    sp.lock.lock();
    putSpan(sp, seg, s, n, true);
    sp.lock.unlock();
}

fn spanLost() void {
    @branchHint(.cold);
    @panic("rig: a large block freed twice, or with another length");
}

/// Grow the span of `old_size` bytes at `p` to `new_size` where it lies:
/// into the free span after it, and with `fresh` into one whose pages
/// are not resident and then into the end of its segment that no span
/// has been carved from, as a List that is its segment's last span
/// finds. False when they are too short.
fn growSpan(h: *Heap, p: usize, old_size: usize, new_size: usize, fresh: bool) bool {
    const seg = spanSegmentOf(p);
    const sp = &seg.heap.spans;
    const s = spanIndex(seg, p);
    const n = spanUnits(old_size);
    const extra = spanUnits(new_size) - n;
    if (extra == 0) return true;
    const next = s + n;
    sp.lock.lock();
    const tag = if (next < seg.used) seg.tags[next] else 0;
    const after: usize = if (tag & tag_free != 0) tag & tag_len else 0;
    const rest = if (next + after == seg.used) span_units - seg.used else 0;
    const cold = tag & tag_cold != 0;
    if (if (fresh) after + rest < extra else cold or after < extra) {
        sp.lock.unlock();
        return false;
    }
    if (after != 0) {
        _ = unlinkSpan(sp, seg, next);
        if (after > extra) linkSpan(sp, seg, next + extra, after - extra, cold);
    }
    const carved = extra -| after;
    seg.used += carved;
    handOutSpan(seg, s, n + extra);
    sp.live += extra * span_unit;
    sp.lock.unlock();
    if (cold) recommit(spanAt(seg, next), @min(after, extra) * span_unit);
    if (carved != 0) {
        // Of the new pages, those a List is likely to fill are faulted
        // in at once.
        const bytes = carved * span_unit;
        _ = span_spare.fetchSub(bytes, .monotonic);
        h.took(bytes);
        _ = coolSpans(seg.heap, false, null);
        prefault(h, spanAt(seg, next + after), likelyFilled(bytes / 2));
    }
    return true;
}

/// Give back to the system the pages of `o`'s warm free spans, all of
/// them or those past its bound (`spanBound`), which new pages taken for
/// a span no free one fitted may leave it past: of those past the bound,
/// the smallest span that alone brings it within, or else the largest,
/// and again, so it keeps its largest warm. Each is taken from its bin
/// and reads as handed out while its pages are given back, then is put
/// back cold, `batch_max` at a time, their pages in one batch (`Batch`):
/// `into`'s, a trim's, else its own. Gives the bytes given back.
fn coolSpans(o: *Heap, all: bool, into: ?*Batch) usize {
    const sp = &o.spans;
    var own: Batch = .{};
    const b = into orelse &own;
    var held: [batch_max]usize = undefined;
    var given: usize = 0;
    while (true) {
        var n: usize = 0;
        while (n < batch_max and sp.warm.held.load(.monotonic) != 0) : (n += 1) {
            sp.lock.lock();
            const bound = if (all) 0 else spanBound(sp);
            const p = if (sp.warm.bytes <= bound) null else findSpan(&sp.warm, @min(spanUnits(sp.warm.bytes - bound), span_units)) orelse
                @intFromPtr(sp.warm.list[63 - @clz(sp.warm.held.raw)].?);
            const at = p orelse {
                sp.lock.unlock();
                break;
            };
            const seg = spanSegmentOf(at);
            const s = spanIndex(seg, at);
            const units = unlinkSpan(sp, seg, s);
            handOutSpan(seg, s, units);
            sp.lock.unlock();
            given += b.add(at, units * span_unit);
            held[n] = at;
        }
        if (n == 0) return given;
        b.flush();
        sp.lock.lock();
        for (held[0..n]) |at| {
            const seg = spanSegmentOf(at);
            const s = spanIndex(seg, at);
            putSpan(sp, seg, s, seg.tags[s], true);
        }
        sp.lock.unlock();
    }
}

// -----------------------------------------------------------------------------
// Segments and heaps
// -----------------------------------------------------------------------------

/// The address space segments are carved from: one reservation, made
/// as the first segment is wanted, which the system backs only as pages
/// are touched, so a heap's growth makes no system call.
const region_size: usize = 64 << 30;
var region_next_var: std.atomic.Value(usize) = .init(0);
const region_next = split.cell(&region_next_var, "alloc.region_next");
var region_end_var: usize = 0;
const region_end = split.cell(&region_end_var, "alloc.region_end");
var region_lock_var: SpinLock = .{};
const region_lock = split.cell(&region_lock_var, "alloc.region_lock");

/// A lock that spins, for the few loads and stores, or the rare system
/// call, it is held across: a region's or a Table's address space, and
/// the spare heaps.
const SpinLock = struct {
    held: std.atomic.Value(bool) = .init(false),

    /// Counted as the scheduler's are, in a program built to be
    /// preempted (`sched.holdOff`): `reserveTable` and the rest may be
    /// inlined into the program's own code.
    fn lock(self: *SpinLock) void {
        if (sched.preempting) sched.holdOff();
        while (self.held.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    }

    fn unlock(self: *SpinLock) void {
        self.held.store(false, .release);
        if (sched.preempting) sched.holdOn();
    }
};

fn mapSegment() ?*Segment {
    if (region_next.load(.acquire) == 0) reserveRegion();
    var at = region_next.load(.monotonic);
    while (at != 0 and at + segment_size <= region_end.*) {
        at = region_next.cmpxchgWeak(at, at + segment_size, .monotonic, .monotonic) orelse return @ptrFromInt(at);
    }
    return mapOwnSegment();
}

fn reserveRegion() void {
    @branchHint(.cold);
    region_lock.lock();
    defer region_lock.unlock();
    if (region_next.load(.monotonic) != 0) return;
    const raw = std.posix.mmap(null, region_size + segment_size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0) catch {
        // No room for it: each segment is mapped on its own.
        region_end.* = 0;
        region_next.store(1, .release);
        return;
    };
    const start = std.mem.alignForward(usize, @intFromPtr(raw.ptr), segment_size);
    region_end.* = start + region_size;
    region_next.store(start, .release);
}

fn mapOwnSegment() ?*Segment {
    // Map twice the size, then give back what lies outside one aligned
    // segment.
    const raw = std.posix.mmap(null, 2 * segment_size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0) catch return null;
    const start = @intFromPtr(raw.ptr);
    const aligned = std.mem.alignForward(usize, start, segment_size);
    if (aligned > start) std.posix.munmap(@alignCast(raw.ptr[0 .. aligned - start]));
    const tail = start + 2 * segment_size - (aligned + segment_size);
    if (tail > 0) std.posix.munmap(@as([*]align(std.heap.page_size_min) u8, @ptrFromInt(aligned + segment_size))[0..tail]);
    return @ptrFromInt(aligned);
}

// -----------------------------------------------------------------------------
// Tables' address space
// -----------------------------------------------------------------------------

/// The address space reserved Tables (`table.zig`) are handed on Linux
/// and the Mac: regions of `table_region_size`, each mapped once, with no
/// memory committed (`MAP_NORESERVE`), and on Linux advised for small
/// pages once, under `madvise` for huge pages (`adviceFor`). A Table
/// takes a range of whole 2 MiB blocks from one (`reserveTable`), which
/// makes no system call while memory has no free 2 MiB blocks to spare,
/// and on Linux one `madvise` while it does, withdrawn with every
/// region's when the blocks run out (`withdrawHuge`); a Table dropped gives its
/// pages back to the system, with `MADV_DONTNEED` on Linux and by
/// mapping its range again in place on the Mac (`MAP_FIXED`), which
/// leaves the range reading as zeros, and its range to the next Table
/// (`unreserveTable`). Under Linux's `always`, a region asks for nothing,
/// and each Table's first 2 MiB ask for small pages; a Table dropped is
/// mapped afresh, as on the Mac, which gives its pages back and leaves
/// the range asking for nothing again, as no advice does. A region is
/// never unmapped while the program runs, so its addresses are never
/// another mapping's but in a hole a dropped Table may leave
/// (`loseTableRange`), and `os.exit` may unmap the rest of it whole
/// (`exitRanges`). Trig's
/// checkers reserve 43 Tables each, 24 MiB to 4 GiB, 53 GiB in all, and
/// a mapping, its advice, and its unmapping for each cost about 8
/// microseconds of system calls. Only release builds take Tables from
/// here: a debug build maps each on its own, so a Table used after it is
/// dropped faults and the leak checker sees each. On the Mac the kernel
/// walks a mapping's whole range as the process ends, touched or not,
/// about 2.4 µs a GiB (0.6 ms for 256 GiB), so its regions are 32 GiB,
/// little more than a Table's largest.
const table_region_size: usize = if (builtin.os.tag.isDarwin()) 32 << 30 else 256 << 30;
/// The regions there may be, 8 TiB in all on Linux and 2 TiB on the Mac;
/// a Table that finds none with room, or is larger than a region, is
/// mapped on its own.
const table_regions_max = if (builtin.os.tag.isDarwin()) 64 else 32;
/// The free ranges kept between Tables. A range that would be one more
/// is given up: its pages are back with the system, and only its
/// addresses go unused.
const table_free_max = 128;

const Range = struct { start: usize, len: usize };

var tables_lock_var: SpinLock = .{};
const tables_lock = split.cell(&tables_lock_var, "alloc.tables_lock");
/// The regions, in the order they were mapped; the newest is handed out
/// from `table_next` to `table_end`.
var table_regions_var: [table_regions_max]Range = undefined;
const table_regions = split.cell(&table_regions_var, "alloc.table_regions");
var table_region_count_var: usize = 0;
const table_region_count = split.cell(&table_region_count_var, "alloc.table_region_count");
/// Whether each region's Tables are kept (`keeper`): a region of kept
/// Tables never carries advice for huge pages, which would refuse their
/// collapse (`MADV_NOHUGEPAGE`) or fault in their frontier huge
/// (`MADV_HUGEPAGE`); the others' Tables follow `reserveTable`'s rule.
var table_region_kept_var: [table_regions_max]bool = @splat(false);
const table_region_kept = split.cell(&table_region_kept_var, "alloc.table_region_kept");
var table_next_var: usize = 0;
const table_next = split.cell(&table_next_var, "alloc.table_next");
var table_end_var: usize = 0;
const table_end = split.cell(&table_end_var, "alloc.table_end");
/// No region could be mapped (`ulimit -v`, strict overcommit): each
/// Table is mapped on its own from then on.
var tables_unmapped_var: bool = false;
const tables_unmapped = split.cell(&tables_unmapped_var, "alloc.tables_unmapped");
/// The ranges given back, by address, none touching another.
var table_free_var: [table_free_max]Range = undefined;
const table_free = split.cell(&table_free_var, "alloc.table_free");
var table_free_count_var: usize = 0;
const table_free_count = split.cell(&table_free_count_var, "alloc.table_free_count");
/// The ranges of dropped Tables that could be neither mapped afresh nor
/// filled (`loseTableRange`): addresses inside a region that are not the
/// Tables'.
const table_holes_max = 16;
var table_holes_var: [table_holes_max]Range = undefined;
const table_holes = split.cell(&table_holes_var, "alloc.table_holes");
var table_hole_count_var: usize = 0;
const table_hole_count = split.cell(&table_hole_count_var, "alloc.table_hole_count");
/// How a test makes mapping a range afresh fail: not, leaving a hole
/// that can be filled, or leaving one that cannot. Test only, so never
/// in a split build, and a plain variable rather than a cell.
var table_remap_fails_for_test: enum { no, remap, and_plug } = .no;
/// Whether any range has asked for huge pages, so a Table that takes a
/// range with no 2 MiB blocks to spare asks for small pages for it
/// (`reserveTable`).
var tables_asked_huge_var: std.atomic.Value(bool) = .init(false);
const tables_asked_huge = split.cell(&tables_asked_huge_var, "alloc.tables_asked_huge");
/// A Table that has not asked for huge pages yet, and the heap it waits
/// on (`tableWaits`).
const WaitingTable = struct { heap: *Heap, start: usize, bytes: usize };
/// The Tables that may wait at once; one more asks as it is reserved, as
/// a busy heap's does.
const table_waiting_max = 512;
var table_waiting_var: [table_waiting_max]WaitingTable = undefined;
const table_waiting = split.cell(&table_waiting_var, "alloc.table_waiting");
var table_waiting_count_var: usize = 0;
const table_waiting_count = split.cell(&table_waiting_count_var, "alloc.table_waiting_count");
/// The Tables handed out and not given back: each holds at least one
/// page-table page once written, which the exit's teardown counts
/// (`exitWork`).
var table_live_var: std.atomic.Value(usize) = .init(0);
const table_live = split.cell(&table_live_var, "alloc.table_live");

/// Whether Tables take their ranges from the regions here: on Linux and
/// the Mac.
const tables_here = builtin.os.tag == .linux or builtin.os.tag.isDarwin();

/// A range of at least `bytes`, from a 2 MiB boundary, for a reserved
/// Table: zeros, none committed. Its first 2 MiB keep small pages, and
/// the rest asks for huge pages while the system has free 2 MiB blocks
/// to spare (`hugeFree`), until a reading finds them gone
/// (`withdrawHuge`), as `table.zig`'s `reserve` describes (on
/// Linux; the Mac has no huge pages to ask for), at once for a heap that
/// does much of the program's work and later for one that does not yet
/// (`tableWaits`). Under `always`, the rest has huge pages unasked and
/// asks for nothing, and the first 2 MiB ask for small pages
/// (`adviceFor`). While a keeper runs (`keeping`), a Table is kept
/// instead and asks for nothing (`reserveKept`); past `kept_max` of them
/// it follows this rule. Null where Tables are not taken from here: off
/// Linux and the Mac, a Table larger than a region, or no region to be
/// had.
pub fn reserveTable(bytes: usize) ?[*]align(huge_page) u8 {
    if (!tables_here) return null;
    const len = std.mem.alignForward(usize, bytes, huge_page);
    if (len > table_region_size) return null;
    // Read before `tables_lock`, which a new region's advice is under.
    if (builtin.os.tag == .linux) _ = thpMode();
    if (keepsTables()) if (reserveKept(bytes)) |p| return p;
    const wants = builtin.os.tag == .linux and len > huge_page;
    const waits_on = if (wants) tableWaits() else null;
    tables_lock.lock();
    const p = takeTableRange(len, false);
    const waiting = p != null and waits_on != null and addWaitingTable(waits_on.?, p.?, bytes);
    tables_lock.unlock();
    const at = p orelse return null;
    _ = table_live.fetchAdd(1, .monotonic);
    if (wants) {
        const spare = hugeFree();
        if (!waiting and spare) {
            askTableHuge(at, bytes);
        } else if (!spare and tables_asked_huge.load(.monotonic)) {
            // A range a dropped Table asked huge pages for keeps the
            // advice (`unreserveTable`): with no 2 MiB blocks to spare,
            // its faults would compact memory.
            std.posix.madvise(@ptrFromInt(at + huge_page), len - huge_page, std.os.linux.MADV.NOHUGEPAGE) catch {};
        }
    }
    _ = ask(at, huge_page, .small);
    return @ptrFromInt(at);
}

/// The heap a Table reserved now waits on before it asks for huge pages,
/// or null if it asks at once: the running thread's heap, unless it does
/// the program's work alone (`leads`), while asking is how a range gets
/// huge pages (`adviceFor`). Asking is a system call that splits a
/// mapping under the lock every thread's faults in it wait on, and a
/// program's Tables are reserved in a burst, one per Table on every
/// worker at once: Trig's four checkers asked 208 times as they were
/// made. A heap that faults in ahead asks for its waiting Tables at its
/// next take from the system, together (`askWaitingTables`). A Table most often stays inside the
/// first 2 MiB, which never ask, on a worker with little to do: Trig on
/// its smallest projects at 8 checkers asked 306 times for 2 huge pages,
/// and ran 4 to 5% slower for it. A worker with much to do comes to
/// fault in ahead, as its first segment fills, and its Tables ask then
/// (`askWaitingTables`), before most of them have left their first 2 MiB.
fn tableWaits() ?*Heap {
    const h = heap() orelse return null;
    if (leads(h)) return null;
    return switch (adviceFor(thpMode(), .huge)) {
        .huge, .huge_if_free => h,
        .nothing, .small => null,
    };
}

/// Record the Table of `bytes` at `at` as waiting on `h`, under
/// `tables_lock`; false if too many wait.
fn addWaitingTable(h: *Heap, at: usize, bytes: usize) bool {
    if (table_waiting_count.* == table_waiting_max) return false;
    table_waiting.*[table_waiting_count.*] = .{ .heap = h, .start = at, .bytes = bytes };
    table_waiting_count.* += 1;
    h.tables_wait = true;
    return true;
}

/// The Tables waiting on `h` now ask for huge pages, while the system
/// has free 2 MiB blocks to spare, tested once for them all, in one
/// batch (`Batch`), which on Linux 6.13 and later takes the lock their
/// mappings change under once a call, not once a Table. A Table
/// dropped on another thread as this runs may have its range advised
/// after it was given back, which costs its next Table's first 2 MiB
/// their small pages and no more.
fn askWaitingTables(h: *Heap) void {
    @branchHint(.cold);
    h.tables_wait = false;
    if (builtin.os.tag != .linux) return;
    const blocks_spare = hugeFree();
    var b: Batch = .{ .advice = std.os.linux.MADV.HUGEPAGE };
    var asked = false;
    while (true) {
        tables_lock.lock();
        const t = takeWaitingTable(h);
        tables_lock.unlock();
        const w = t orelse break;
        if (!blocks_spare) continue;
        tables_asked_huge.store(true, .monotonic);
        // From the byte before its second 2 MiB: `add` takes the pages
        // past the one that holds its first byte.
        _ = b.add(w.start + huge_page - 1, w.bytes - huge_page + 1);
        asked = true;
    }
    b.flush();
    if (asked) askedHuge();
}

/// One of the Tables waiting on `h`, no longer waiting, under
/// `tables_lock`.
fn takeWaitingTable(h: *Heap) ?WaitingTable {
    var i = table_waiting_count.*;
    while (i > 0) {
        i -= 1;
        const w = table_waiting.*[i];
        if (w.heap != h) continue;
        table_waiting_count.* -= 1;
        table_waiting.*[i] = table_waiting.*[table_waiting_count.*];
        return w;
    }
    return null;
}

/// The Table at `at` is given back and waits no more, under
/// `tables_lock`.
fn stopWaitingTable(at: usize) void {
    for (table_waiting.*[0..table_waiting_count.*], 0..) |w, i| {
        if (w.start != at) continue;
        table_waiting_count.* -= 1;
        table_waiting.*[i] = table_waiting.*[table_waiting_count.*];
        return;
    }
}

/// The Table of `bytes` at `at` asks for huge pages past its first 2 MiB.
fn askTableHuge(at: usize, bytes: usize) void {
    tables_asked_huge.store(true, .monotonic);
    std.posix.madvise(@ptrFromInt(at + huge_page), bytes - huge_page, std.os.linux.MADV.HUGEPAGE) catch {};
    askedHuge();
}

/// Give back the range of a Table of `bytes` at `p`, if it is one
/// `reserveTable` handed out: its pages to the system, and the range to
/// the next Table. On Linux the range keeps any advice for huge pages:
/// advising it again changes the region's mapping, under the lock every
/// thread's faults in it wait on, as each of Trig's checkers drops its
/// 46 Tables while the last checkers still run; the next Table there
/// asks for small pages for its first 2 MiB, and for the rest when no
/// 2 MiB blocks are spare (`reserveTable`). Under
/// Linux's `always`, where its first 2 MiB asked for small pages, and on
/// the Mac, it is mapped afresh, which asks for nothing. A range that
/// cannot be is not used again: on Linux it is set aside
/// (`loseTableRange`); on the Mac, where its old mapping stays, it keeps
/// its pages and stays the region's.
///
/// A kept Table gives back its gap with it (`reserveKept`), and is
/// forgotten by the keeper; one the keeper is working on as it is
/// dropped is given back by the keeper once its call returns
/// (`forgetKept`), so the keeper never touches a range given back.
pub fn unreserveTable(p: [*]u8, bytes: usize) bool {
    if (!tables_here) return false;
    const at = @intFromPtr(p);
    var len = std.mem.alignForward(usize, bytes, huge_page);
    tables_lock.lock();
    var mine = false;
    for (table_regions[0..table_region_count.*]) |r| mine = mine or (r.start <= at and at < r.start + r.len);
    for (table_holes[0..table_hole_count.*]) |r| mine = mine and !(r.start <= at and at < r.start + r.len);
    const kept: Forgot = if (mine) forgetKept(at) else .not_kept;
    if (mine) stopWaitingTable(at);
    tables_lock.unlock();
    if (!mine) return false;
    _ = table_live.fetchSub(1, .monotonic);
    switch (kept) {
        .not_kept => {},
        .forgotten, .forgotten_advised => len = keptTaken(bytes),
        .keeper_gives_back => return true,
    }
    giveTableBack(at, len, kept == .forgotten_advised);
    return true;
}

/// Give the `len` bytes at `at`, a Table's range no longer used, back:
/// its pages to the system, and the range to the next Table
/// (`unreserveTable`). A kept Table some of whose pieces asked for huge
/// pages (`populateTable`) is mapped afresh, as under `always`, which
/// leaves its range asking for nothing again, as no advice does.
fn giveTableBack(at: usize, len: usize, advised: bool) void {
    const range: [*]align(huge_page) u8 = @ptrFromInt(at);
    if (builtin.os.tag == .linux and !advised and adviceFor(thpMode(), .small) != .small) {
        std.posix.madvise(range, len, std.os.linux.MADV.DONTNEED) catch {};
    } else if (!mapTableRangeAfresh(range, len)) {
        if (builtin.os.tag == .linux) loseTableRange(range, len);
        return;
    }
    tables_lock.lock();
    giveTableRange(at, len);
    tables_lock.unlock();
}

/// Map the `len` bytes at `range` afresh (`MAP_FIXED`), which gives its
/// pages back and leaves it asking for nothing. False if the system
/// could not: a Linux before 6.12 may then have unmapped the range and
/// mapped nothing in its place, and the Mac keeps the old mapping.
fn mapTableRangeAfresh(range: [*]align(huge_page) u8, len: usize) bool {
    if (comptime builtin.is_test) if (table_remap_fails_for_test != .no) {
        // As such a Linux may fail: the old mapping gone, no new one.
        std.posix.munmap(range[0..len]);
        return false;
    };
    _ = std.posix.mmap(range, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true, .FIXED = true }, -1, 0) catch return false;
    return true;
}

/// Set aside the range of a Table that could not be mapped afresh: its
/// pages go back to the system, and it is never handed out again. So
/// that nothing the system maps later lands inside a region, where a
/// Table given back would be taken for one of the region's, a hole it
/// may have left is filled by a mapping no access may touch
/// (`PROT_NONE`, `MAP_FIXED_NOREPLACE`, which fails where anything is
/// mapped). A range that cannot be filled so is kept as a hole
/// (`table_holes`), which `unreserveTable` takes for no Table's; past
/// `table_holes_max` of them the program panics rather than risk it.
fn loseTableRange(range: [*]align(huge_page) u8, len: usize) void {
    @branchHint(.cold);
    std.posix.madvise(range, len, std.os.linux.MADV.DONTNEED) catch {};
    if (plugTableRange(range, len)) return;
    tables_lock.lock();
    defer tables_lock.unlock();
    if (table_hole_count.* == table_holes_max) @panic("rig: the system could not take back the ranges of dropped tables");
    table_holes[table_hole_count.*] = .{ .start = @intFromPtr(range), .len = len };
    table_hole_count.* += 1;
}

/// Fill the `len` bytes at `range` with a mapping no access may touch.
/// False if any of it is mapped already, or Linux could not.
fn plugTableRange(range: [*]align(huge_page) u8, len: usize) bool {
    if (comptime builtin.is_test) if (table_remap_fails_for_test == .and_plug) return false;
    const got = std.posix.mmap(range, len, .{}, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true, .FIXED_NOREPLACE = true }, -1, 0) catch return false;
    if (@intFromPtr(got.ptr) == @intFromPtr(range)) return true;
    // A Linux before 4.17 takes the address as a hint and maps elsewhere.
    std.posix.munmap(got);
    return false;
}

/// `len` bytes of the Tables' address space, of a region whose Tables
/// are `kept` or not (`table_region_kept`): the smallest free range of
/// one that holds them, else the newest region's rest, if it is one,
/// else a new region. Under `tables_lock`.
fn takeTableRange(len: usize, kept: bool) ?usize {
    var best: ?usize = null;
    for (table_free[0..table_free_count.*], 0..) |r, i| {
        if (r.len >= len and (best == null or r.len < table_free[best.?].len) and regionKept(r.start) == kept) best = i;
    }
    if (best) |i| {
        const r = &table_free[i];
        const p = r.start;
        r.start += len;
        r.len -= len;
        if (r.len == 0) {
            std.mem.copyForwards(Range, table_free[i .. table_free_count.* - 1], table_free[i + 1 .. table_free_count.*]);
            table_free_count.* -= 1;
        }
        return p;
    }
    const newest_kept = table_region_count.* > 0 and table_region_kept[table_region_count.* - 1];
    if ((table_end.* - table_next.* < len or newest_kept != kept) and !newTableRegion(kept)) return null;
    const p = table_next.*;
    table_next.* += len;
    return p;
}

/// Whether the region that holds `p` is one of kept Tables
/// (`table_region_kept`). Under `tables_lock`.
fn regionKept(p: usize) bool {
    for (table_regions[0..table_region_count.*], 0..) |r, i| {
        if (r.start <= p and p < r.start + r.len) return table_region_kept[i];
    }
    return false;
}

/// Map a new region, of kept Tables or not, on Linux advised for small
/// pages under `madvise` (`Thp`) unless it is of kept Tables, which ask
/// for nothing, and give the newest one's rest to the free ranges. Two
/// regions' ranges never touch, as each mapping holds 2 MiB past its
/// region, so no free range spans two. Under `tables_lock`.
fn newTableRegion(kept: bool) bool {
    @branchHint(.cold);
    if (tables_unmapped.* or table_region_count.* == table_regions_max) return false;
    const raw = std.posix.mmap(null, table_region_size + huge_page, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0) catch {
        tables_unmapped.* = true;
        return false;
    };
    if (builtin.os.tag == .linux and !kept) {
        const mode = thpMode();
        if (!mode.off and !mode.by_default) std.posix.madvise(raw.ptr, raw.len, std.os.linux.MADV.NOHUGEPAGE) catch {};
    }
    const start = std.mem.alignForward(usize, @intFromPtr(raw.ptr), huge_page);
    if (table_end.* > table_next.*) giveTableRange(table_next.*, table_end.* - table_next.*);
    table_regions[table_region_count.*] = .{ .start = start, .len = table_region_size };
    table_region_kept[table_region_count.*] = kept;
    table_region_count.* += 1;
    table_next.* = start;
    table_end.* = start + table_region_size;
    return true;
}

/// Put `len` bytes at `p` back: onto the newest region's rest when they
/// end there, else among the free ranges, joined to those they touch.
/// Under `tables_lock`.
fn giveTableRange(p: usize, len: usize) void {
    if (p + len == table_next.*) {
        table_next.* = p;
        // A free range that now ends at the rest joins it.
        for (table_free[0..table_free_count.*], 0..) |r, i| if (r.start + r.len == p) {
            table_next.* = r.start;
            std.mem.copyForwards(Range, table_free[i .. table_free_count.* - 1], table_free[i + 1 .. table_free_count.*]);
            table_free_count.* -= 1;
            break;
        };
        return;
    }
    // The first free range after `p`.
    var i: usize = 0;
    while (i < table_free_count.* and table_free[i].start < p) i += 1;
    const joins_before = i > 0 and table_free[i - 1].start + table_free[i - 1].len == p;
    const joins_after = i < table_free_count.* and p + len == table_free[i].start;
    if (joins_before and joins_after) {
        table_free[i - 1].len += len + table_free[i].len;
        std.mem.copyForwards(Range, table_free[i .. table_free_count.* - 1], table_free[i + 1 .. table_free_count.*]);
        table_free_count.* -= 1;
    } else if (joins_before) {
        table_free[i - 1].len += len;
    } else if (joins_after) {
        table_free[i].start = p;
        table_free[i].len += len;
    } else if (table_free_count.* < table_free_max) {
        std.mem.copyBackwards(Range, table_free[i + 1 .. table_free_count.* + 1], table_free[i..table_free_count.*]);
        table_free[i] = .{ .start = p, .len = len };
        table_free_count.* += 1;
    }
}

// -----------------------------------------------------------------------------
// The keeper: huge pages for a kept Table's pieces, ahead of the program
// -----------------------------------------------------------------------------

// A Table that asks for huge pages faults in 2 MiB at its first touch of
// each, and its last piece holds what is not written yet: on Trig's
// mikro-orm, 52 MB at two checkers and 115 MB at eight, all of it in the
// Tables' frontier pieces (a census of its peak, burst). A
// kept Table asks for nothing, so it faults small pages, and the keeper,
// on the preemption monitor's thread (`sched.watchSlices`), faults its
// next pages in ahead of the program (`MADV_POPULATE_WRITE`). Its first
// piece keeps small pages; once the frontier nears the start of a later
// piece, the keeper makes that whole piece a huge page before the
// program reaches it (`keepAhead`), one huge fault on the monitor's
// thread. Where it cannot, as memory is fragmented, it falls back to
// turning each 2 MiB piece wholly written, one piece behind the
// frontier, into a huge page (`MADV_COLLAPSE`). The program's own
// threads take a fault only at the page past what the keeper filled, its
// tripwire, or where they outrun it; the zeroing of a piece made huge
// ahead, and the copy a collapse makes, run on the monitor's.

/// Whether a keeper runs, or is about to: on Linux, from when a program
/// decides to start its preemption monitor, whose thread the keeper
/// runs on (`startKeeper`), until it stops it (`stopKeeper`).
var keeping_var: std.atomic.Value(bool) = .init(false);
const keeping = split.cell(&keeping_var, "alloc.keeping");

/// Whether a Table reserved now is kept (`reserveKept`): while a keeper
/// runs (`keeping`), under `madvise` for huge pages with a `defrag` that
/// compacts (`adviceFor`'s `huge_if_free`). A program with no monitor,
/// and every other mode, keeps `reserveTable`'s rule: under `always`
/// faults take huge pages unasked, under `never` none may be made, and
/// `MADV_COLLAPSE` heeds neither, and where no fault compacts (`defer`,
/// `never`) a Table asks with no reading.
fn keepsTables() bool {
    return keeping.load(.monotonic) and adviceFor(thpMode(), .huge) == .huge_if_free;
}

/// The Tables kept at most; one more follows `reserveTable`'s rule.
/// Trig's eight checkers keep 344.
const kept_max = 512;

/// A kept Table, as the keeper sees it. Its range is at `start` (2 MiB
/// aligned), its pieces, and a gap past them (`keptTaken`).
const KeptTable = struct {
    start: usize = 0,
    /// Its bytes, in whole pages: the keeper fills nothing past them.
    len: usize = 0,
    /// Every page below it is resident, written by the program or filled
    /// by the keeper; the page at it is the tripwire.
    filled: usize = 0,
    /// How far the program has written, as far as the keeper has seen:
    /// the frontier.
    written: usize = 0,
    /// The pieces below it are huge, or stay small for good.
    collapsed: usize = 0,
    /// The collapses of piece `collapsed` that failed.
    fails: u8 = 0,
    /// How many times its step has doubled (`stepFor`).
    boost: u8 = 0,
    /// Looks in a row that found its tripwire untouched: it is looked
    /// at once in 2^`idle` turns.
    idle: u8 = 0,
    /// The turn it is next looked at, and the turn the keeper last saw
    /// it written further.
    due: u64 = 0,
    seen: u64 = 0,
    /// The pieces from `grown_from` to `grown_to` a `grow` faulted in
    /// huge (`populateTable`), which need no collapse; and whether any
    /// piece of it asked for huge pages, so its range is mapped afresh
    /// as it is given back.
    grown_from: usize = 0,
    grown_to: usize = 0,
    advised: bool = false,
    used: bool = false,
    /// The keeper works on it, outside `tables_lock`.
    busy: bool = false,
    /// Dropped while `busy`: the keeper gives its range back.
    dropped: bool = false,
    /// The pieces from `collapsed` on, a bit each for 64 of them, that need
    /// no collapse: made huge ahead of the program, or asking for huge
    /// pages (`hintAhead`, `hugeAhead`), or of an earlier `grow` than the
    /// last (`markGrown`); and whether the keeper reads before `filled`'s
    /// end for the program's writes (`aheadProbe`), as a look sees none in
    /// pages already resident: a piece made huge ahead, or small pages
    /// filled up to the start of the next piece. A piece 64 or more past
    /// `collapsed` gets no bit, and is collapsed as any, at worst again.
    huge_ahead: u64 = 0,
    pending: bool = false,
    /// The offset of the next piece, which asks for huge pages
    /// (`hintAhead`) and is not yet faulted in; or 0.
    hint: usize = 0,
    /// Its pieces are a mapping of their own (`splitKept`), made just
    /// before its first collapse.
    split: bool = false,

    /// Whether `piece` needs no collapse: a `grow` faulted it in huge, or
    /// its bit says so (`huge_ahead`).
    fn madeHuge(t: KeptTable, piece: usize) bool {
        if (piece >= t.grown_from and piece < t.grown_to) return true;
        if (piece < t.collapsed or piece - t.collapsed >= 64) return false;
        return t.huge_ahead >> @intCast(piece - t.collapsed) & 1 != 0;
    }

    /// Mark `piece` as needing no collapse, or as needing one.
    fn markHuge(t: *KeptTable, piece: usize, huge: bool) void {
        if (piece < t.collapsed or piece - t.collapsed >= 64) return;
        const bit = @as(u64, 1) << @intCast(piece - t.collapsed);
        if (huge) t.huge_ahead |= bit else t.huge_ahead &= ~bit;
    }

    /// The pieces below `to` are huge, or stay small for good.
    fn passTo(t: *KeptTable, to: usize) void {
        const by = to - t.collapsed;
        t.huge_ahead = if (by >= 64) 0 else t.huge_ahead >> @intCast(by);
        t.collapsed = to;
        t.fails = 0;
    }
};

/// The kept Tables, under `tables_lock`, and the keeper's own state,
/// which only the thread it runs on reads and writes.
const Keeper = struct {
    tables: [kept_max]KeptTable = @splat(.{}),
    /// The slots in use lie below it.
    high: usize = 0,
    /// Where the next turn starts looking, so each Table gets its turn.
    cursor: usize = 0,
    /// The keeper's turns, and when the last began.
    turn: u64 = 0,
    last_turn: i96 = 0,
    /// When the last collapse was tried.
    last_collapse: i96 = 0,
    /// Linux refused a collapse (before 6.1, or a mapping that may not
    /// have huge pages): the keeper only fills ahead.
    collapse_refused: bool = false,
    /// The last reading that a collapse waited on had no free blocks for
    /// it (`collapseFree`): until a turn that may collapse finds blocks
    /// again, a Table with a piece to collapse backs off as an idle one
    /// (`waitFor`).
    collapse_closed: bool = false,
    /// No piece is made huge ahead before this time, and the back-off
    /// the next failure sets; and what the keeper did, for `keepReport`.
    ahead_after: i96 = 0,
    ahead_backoff: i96 = ahead_backoff_least,
    stats: KeepStats = .{},
};
var keeper_var: Keeper = .{};

/// What the keeper did, counted for `keepReport`.
const KeepStats = struct {
    /// The keeper's turns, and the Tables they looked at in all.
    turns: u64 = 0,
    looks: u64 = 0,
    ahead_tries: u64 = 0,
    ahead_huge: u64 = 0,
    ahead_small: u64 = 0,
    ahead_closed: u64 = 0,
    ahead_ns: u64 = 0,
    ahead_ns_max: u64 = 0,
    probes_hit: u64 = 0,
    hints: u64 = 0,
    /// Pieces that asked (`hintAhead`) and that the program faulted in
    /// itself before the keeper did.
    late: u64 = 0,
    /// Pieces that asked and that the program faulted in whole before the
    /// keeper looked again: it never populated them.
    reached: u64 = 0,
    /// Pieces left to a later turn, as the turn had filled its 2 MiB.
    ahead_deferred: u64 = 0,
    collapses: u64 = 0,
    fill_bytes: u64 = 0,
    /// Of kept segments (`keepSegments`): the pieces made huge, the
    /// collapses that failed and those refused, the pieces left small,
    /// and the bytes faulted in small ahead of their heaps.
    seg_huge: u64 = 0,
    seg_failed: u64 = 0,
    seg_refused: u64 = 0,
    seg_small: u64 = 0,
    seg_fill_bytes: u64 = 0,
};

/// A kept Table's first piece is never collapsed, as a Table that asks
/// keeps its first 2 MiB small (`reserveTable`): most Tables never pass
/// it, and a collapse preempts every worker. The unit tests of the
/// keeper's collapses count it.
const piece0_small = !builtin.is_test;

/// The back-off after a piece made huge ahead fell back to small pages,
/// at least and at most; it doubles with each failure.
const ahead_backoff_least: i96 = 4 * std.time.ns_per_ms;
const ahead_backoff_most: i96 = std.time.ns_per_s;
/// A piece made huge ahead slower than this backs off as a failure does,
/// as one that compacted memory.
const ahead_slow_ns: u64 = 2 * std.time.ns_per_ms;
/// How near its next piece the frontier must be for the keeper to have
/// that piece ask for huge pages (`hintAhead`), and no nearer: a fill
/// that would reach the piece sooner stops at its start.
const ahead_near: usize = 512 << 10;
/// How near its next piece the frontier must be for the keeper to fault
/// that piece in huge (`hugeAhead`). The advice commits no memory, so a
/// Table that stops growing between the two holds no page it never
/// wrote, and one that outruns the keeper faults the piece in huge
/// itself, on its first write there.
const ahead_populate: usize = 32 << 10;
const keeper = split.cell(&keeper_var, "alloc.keeper");

/// How often the keeper takes a turn: the monitor's period while a
/// worker runs a fiber.
const keep_period_ns: i96 = std.time.ns_per_ms;
/// How long a monitor in a hurry, its look every 50 µs while work waits
/// at a busy worker, may put off the keeper's turn.
const keep_late_ns: i96 = 4 * std.time.ns_per_ms;
/// The Tables looked at in a turn.
const keep_looks_most = 128;
/// The bytes filled ahead in a turn, in all, small pages and pieces
/// faulted in huge (`hugeAhead`, 2 MiB each): about 250 µs of the
/// kernel's work (burst), and twice what Trig's Tables grow by in a
/// millisecond at eight checkers.
const keep_fill_most: usize = 2 << 20;
/// At most one collapse a turn, and none within this long of the last.
/// A collapse holds the address space's lock for writing while it
/// copies, about 0.6 ms, and every `mmap`, `munmap`, and `madvise` of
/// the process waits on it, as does every fault in the mapping it is in:
/// so at most about a quarter of the time is spent so, never in a burst.
/// Collapsing every whole piece, Trig's mikro-orm makes about 70 a
/// second at two checkers and 150 at eight; this allows 500.
const collapse_gap_ns: i96 = 2 * std.time.ns_per_ms;
/// How far past its tripwire a look reads a Table's pages in a turn,
/// in windows of a piece each, one `mincore` a window.
const keep_windows_most = 8;
/// A Table untouched for a while is looked at once in 2^this turns: a
/// Table that grows again after a pause is faulted in by the program
/// until its next look, so the wait stays short, and a look at an idle
/// one is a `mincore` of one page, a fraction of a microsecond.
const keep_idle_most = 3;
/// The same while a Table's next piece asks for huge pages and the
/// keeper reads 32 KiB before it (`aheadProbe`): every other turn.
const keep_idle_asked = 1;
/// The same while the keeper reads 512 KiB before a Table's next piece,
/// which has not asked (`aheadProbe`): every 4 turns, so a Table that
/// resumes at up to 128 KiB a millisecond is seen before it reaches the
/// piece.
const keep_idle_pending = 2;
/// The step at least and at most, as a Table grows, and doubled at most
/// this many times while the program outruns it (`stepFor`).
const keep_step_least: usize = 16 << 10;
const keep_step_most: usize = 256 << 10;
const keep_boost_most = 3;
/// Failed collapses of a piece before it stays small.
const keep_fails_most = 3;

/// `MADV_COLLAPSE` (Linux 6.1): make the 2 MiB pieces of a range huge
/// pages now, copying their small ones, whatever the mode for huge pages
/// says; refused (`EINVAL`) where the mapping asked for small pages.
const madv_collapse: u32 = 25;

/// The program is about to start its preemption monitor
/// (`sched.startWorkers`): Tables reserved from now are kept, where the
/// mode for huge pages makes a range ask for them while free blocks are
/// there (`keepsTables`), a test the first Table makes, so the program's
/// start reads no file. Before any Table of a program that starts its
/// workers as `main` starts (`sched.startAhead`).
pub fn startKeeper() void {
    if (builtin.os.tag != .linux) return;
    if (builtin.is_test and !keeps_for_test) return;
    keeping.store(true, .monotonic);
}

/// The monitor will not start, or stops: Tables reserved from now follow
/// `reserveTable`'s rule. Those kept keep the pages they have, and are
/// given back as any Table is.
pub fn stopKeeper() void {
    keeping.store(false, .monotonic);
}

/// The range a kept Table of `bytes` takes: its whole pieces, and a gap
/// of one piece past them (`reserveKept`).
fn keptTaken(bytes: usize) usize {
    return std.mem.alignForward(usize, bytes, huge_page) + huge_page;
}

/// A range for a Table of `bytes`, kept: from a region of kept Tables,
/// which never asks for huge pages (`newTableRegion`), with no advice,
/// so its faults take small pages and the keeper may make its pieces
/// huge. Past its pieces lies a gap of one piece that no Table takes,
/// which the keeper makes a mapping apart before it first collapses one
/// of them (`splitKept`); until then the kept Tables of a region may
/// share a mapping, and their reservation makes no system call. Null if
/// `kept_max` Tables are kept, or no range is to be had.
fn reserveKept(bytes: usize) ?[*]align(huge_page) u8 {
    const taken = keptTaken(bytes);
    if (taken > table_region_size) return null;
    const k = keeper;
    tables_lock.lock();
    var slot: ?usize = null;
    for (&k.tables, 0..) |*t, i| if (!t.used) {
        slot = i;
        break;
    };
    const p = if (slot != null) takeTableRange(taken, true) else null;
    if (p) |at| {
        const i = slot.?;
        k.tables[i] = .{ .start = at, .len = std.mem.alignForward(usize, bytes, std.heap.pageSize()), .used = true };
        k.high = @max(k.high, i + 1);
    }
    tables_lock.unlock();
    const at = p orelse return null;
    _ = table_live.fetchAdd(1, .monotonic);
    return @ptrFromInt(at);
}

/// Make the pieces of the kept Table `t` a mapping of their own, on the
/// keeper's thread just before its first collapse: its gap, which
/// nothing touches, asks to be left out of a core dump (`MADV_DONTDUMP`),
/// and its pieces to be dumped (`MADV_DODUMP`), as an earlier Table's
/// gap may lie among them. A collapse holds its mapping's lock for its
/// whole copy, and every fault in that mapping waits on it, so it then
/// stops faults in no other Table. Two calls that take the address
/// space's lock for writing, made only for the Tables the keeper
/// collapses, not for each as a worker reserves it: on Trig's Compiler at
/// eight checkers (burst), its calls that take that lock for writing fall
/// from 914 a run to 25.
fn splitKept(t: KeptTable) void {
    if (builtin.os.tag != .linux) return;
    const linux = std.os.linux;
    const pieces = keptTaken(t.len) - huge_page;
    _ = linux.madvise(@ptrFromInt(t.start), pieces, linux.MADV.DODUMP);
    _ = linux.madvise(@ptrFromInt(t.start + pieces), huge_page, linux.MADV.DONTDUMP);
}

/// Fault in the pages of the bytes `lo` to `hi` of the reserved Table at
/// `base` for writing (`MADV_POPULATE_WRITE`), as `table.zig`'s `grow`
/// does for the slots it pushes at once; the range widens to whole
/// pages. A kept Table's pieces wholly inside it ask for huge pages
/// first (`MADV_HUGEPAGE`), while a reading has free blocks for them and
/// `huge_floor` more (`hugeFreeFor`), so they fault in 2 MiB at a time,
/// as a Table that asks does: the pages are committed either way, and
/// small, each 2 MiB would take 512 faults on the program's thread where
/// a Table that asked takes one, and a collapse later. The keeper then
/// takes them as collapsed (`grown_from`), and the Table's range is
/// mapped afresh as it is given back (`giveTableBack`). A refusal (a
/// kernel before 5.14) leaves the pages to fault in as they are written.
pub fn populateTable(base: usize, lo: usize, hi: usize) void {
    if (builtin.os.tag != .linux) return;
    const page = std.heap.pageSize();
    const start = std.mem.alignBackward(usize, base + lo, page);
    const stop = std.mem.alignForward(usize, base + hi, page);
    const first = std.mem.alignForward(usize, start, huge_page);
    const last = std.mem.alignBackward(usize, stop, huge_page);
    if (last > first and keeping.load(.monotonic) and keptAt(base) and hugeFreeFor((last - first) / huge_page)) {
        markGrown(base, (first - base) / huge_page, (last - base) / huge_page);
        _ = std.os.linux.madvise(@ptrFromInt(first), last - first, std.os.linux.MADV.HUGEPAGE);
    }
    _ = std.os.linux.madvise(@ptrFromInt(start), stop - start, madv_populate_write);
}

/// A `grow` of the kept Table at `base` asks for huge pages for its
/// pieces `from` to `to` (`populateTable`): the keeper takes them as
/// collapsed, and its range is mapped afresh as it is given back. The
/// pieces of the grow before it keep their mark in `huge_ahead`, those
/// within its 64.
fn markGrown(base: usize, from: usize, to: usize) void {
    tables_lock.lock();
    defer tables_lock.unlock();
    for (keeper.tables[0..keeper.high]) |*t| if (t.used and t.start == base) {
        t.advised = true;
        var piece = @max(t.grown_from, t.collapsed);
        while (piece < @min(t.grown_to, t.collapsed + 64)) : (piece += 1) t.markHuge(piece, true);
        t.grown_from = from;
        t.grown_to = to;
    };
}

/// Whether the Table at `base` is kept.
fn keptAt(base: usize) bool {
    tables_lock.lock();
    defer tables_lock.unlock();
    for (keeper.tables[0..keeper.high]) |t| if (t.used and t.start == base) return true;
    return false;
}

/// What `forgetKept` did with a Table given back.
const Forgot = enum { not_kept, forgotten, forgotten_advised, keeper_gives_back };

/// The Table at `at` is given back, under `tables_lock`: the keeper
/// forgets it, or, as it works on it now, gives its range back once its
/// call returns, so it never touches a range a Table may take again.
fn forgetKept(at: usize) Forgot {
    const k = keeper;
    for (k.tables[0..k.high]) |*t| {
        if (!t.used or t.start != at or t.dropped) continue;
        if (t.busy) {
            t.dropped = true;
            return .keeper_gives_back;
        }
        const advised = t.advised;
        t.* = .{};
        while (k.high > 0 and !k.tables[k.high - 1].used) k.high -= 1;
        return if (advised) .forgotten_advised else .forgotten;
    }
    return .not_kept;
}

/// A look of the preemption monitor (`sched.watchSlices`): while Tables
/// are kept, the keeper's turn, at most once a `keep_period_ns`; a look
/// in a hurry (`hurried`) puts it off for up to `keep_late_ns`, so the
/// monitor's signals wait on no collapse.
pub fn keepTables(now: i96, hurried: bool) void {
    if (!keeping.load(.monotonic)) return;
    const k = keeper;
    const since = now - k.last_turn;
    if (since < keep_period_ns or (hurried and since < keep_late_ns)) return;
    k.last_turn = now;
    keepTurn(now);
}

/// What a turn has left to spend: bytes to fill, and whether it may
/// still collapse a piece.
const Turn = struct { fill_left: usize, may_collapse: bool, collapsed: bool = false, now: i96 = 0, heap_fill_left: usize = heap_fill_most };

/// One turn of the keeper: up to `keep_looks_most` Tables that are due,
/// from where the last turn stopped, each looked at (`lookAt`), filled
/// ahead, and one piece of one of them collapsed (`keepOne`). Each is
/// taken under `tables_lock`, worked on outside it (no system call is
/// made under a spin lock), and put back under it; one dropped meanwhile
/// is given back here (`forgetKept`).
fn keepTurn(now: i96) void {
    const k = keeper;
    k.turn += 1;
    k.stats.turns += 1;
    var turn: Turn = .{ .fill_left = keep_fill_most, .may_collapse = !k.collapse_refused and now - k.last_collapse >= collapse_gap_ns, .now = now };
    if (k.collapse_closed and turn.may_collapse and collapseFree()) {
        // A reading has blocks again: the Tables that backed off with a
        // piece to collapse are due now.
        k.collapse_closed = false;
        tables_lock.lock();
        for (k.tables[0..k.high]) |*t| if (t.used and collapseDue(t.*)) {
            t.due = @min(t.due, k.turn);
        };
        tables_lock.unlock();
    }
    var j: usize = 0;
    var looks: usize = 0;
    while (looks < keep_looks_most) : (looks += 1) {
        tables_lock.lock();
        const high = k.high;
        const found: ?usize = while (j < high) : (j += 1) {
            const i = (k.cursor + j) % high;
            const t = &k.tables[i];
            if (t.used and !t.dropped and t.due <= k.turn) break i;
        } else null;
        const i = found orelse {
            tables_lock.unlock();
            break;
        };
        j += 1;
        k.stats.looks += 1;
        const t = &k.tables[i];
        t.busy = true;
        const was = t.*;
        tables_lock.unlock();
        var next = keepOne(was, &turn);
        next.busy = false;
        tables_lock.lock();
        const dropped = t.dropped;
        // Whether any piece asked for huge pages: a `grow` meanwhile, or
        // this call (`hintAhead`, `hugeAhead`), so a Table dropped during
        // it is still mapped afresh as it is given back.
        const advised = t.advised or next.advised;
        if (dropped) {
            t.* = .{};
            while (k.high > 0 and !k.tables[k.high - 1].used) k.high -= 1;
        } else {
            // What a `grow` recorded meanwhile (`markGrown`) stays: its
            // pieces, and the earlier grow's it marked, from `collapsed`
            // as it was.
            next.advised = advised;
            next.grown_from = t.grown_from;
            next.grown_to = t.grown_to;
            var grew = t.*;
            grew.huge_ahead &= ~was.huge_ahead;
            grew.passTo(next.collapsed);
            next.huge_ahead |= grew.huge_ahead;
            t.* = next;
        }
        tables_lock.unlock();
        if (dropped) giveKeptBack(was.start, keptTaken(was.len), advised);
    }
    keepSegments(&turn);
    if (turn.collapsed) k.last_collapse = now;
    // A turn that looked at every due Table starts the next one slot on,
    // so the same Tables do not spend the fill first each turn.
    k.cursor += if (looks < keep_looks_most) j + 1 else j;
}

/// The keeper's work on one Table `t` this turn, and what it now knows
/// of it: its look and plan (`planTable`), the piece it makes huge ahead
/// (`keepAhead`) or else the pages it fills ahead, and its pieces behind
/// the lag piece (`planTable`): it passes over at once those that need
/// no collapse, the first piece, those made huge ahead or by a `grow`,
/// and every one once Linux refuses a collapse; and, if the turn may
/// collapse, those not wholly resident (a program wrote them with gaps),
/// and collapses the next while a reading has free 2 MiB blocks for it
/// (`collapseFree`),
/// splitting the Table's mapping before its first collapse
/// (`splitKept`). It is due next turn while a piece waits to be
/// collapsed (`waitFor`).
fn keepOne(t: KeptTable, turn: *Turn) KeptTable {
    const look = lookAt(t);
    const plan = planTable(t, look, turn.fill_left, keeper.turn, std.heap.pageSize());
    var n = plan.next;
    if (look.lead > 0) n.pending = false;
    if (!keepAhead(t, look, plan, &n, turn) and plan.fill_to > plan.fill_from) {
        keepFill(t.start + plan.fill_from, plan.fill_to - plan.fill_from);
        turn.fill_left -= plan.fill_to - plan.fill_from;
        keeper.stats.fill_bytes += plan.fill_to - plan.fill_from;
    }
    while (collapseDue(n)) {
        const piece = n.collapsed;
        if (keeper.collapse_refused or (piece == 0 and (piece0_small or (builtin.is_test and piece0_small_for_test))) or n.madeHuge(piece)) {
            n.passTo(piece + 1);
            continue;
        }
        if (!turn.may_collapse) break;
        const at = t.start + piece * huge_page;
        if (!wholeResident(at)) {
            n.passTo(piece + 1);
            continue;
        }
        turn.may_collapse = false;
        if (!collapseFree()) {
            keeper.collapse_closed = true;
            break;
        }
        if (!n.split) {
            splitKept(t);
            n.split = true;
        }
        turn.collapsed = true;
        keeper.stats.collapses += 1;
        switch (keepCollapse(at)) {
            .done => n.passTo(piece + 1),
            .refused => {
                keeper.collapse_refused = true;
                segments_refused.store(true, .monotonic);
            },
            .failed => {
                n.fails += 1;
                if (n.fails < keep_fails_most) break;
                n.passTo(piece + 1);
            },
        }
    }
    n.due = keeper.turn + waitFor(n);
    return n;
}

/// Whether `t` has a piece to collapse or pass over: the first not yet
/// collapsed, if it lies below the lag piece, the one just behind the
/// frontier's, which the program still writes and reads most (a
/// collapse stops every access to the piece it copies). The frontier's
/// piece is never collapsed, nor the last of a Table that stops growing.
fn collapseDue(t: KeptTable) bool {
    return t.collapsed + 2 <= t.written / huge_page;
}

/// The turns until `t` is looked at again: the next, while it moves
/// (`idle` 0) or a piece waits to be collapsed (`collapseDue`) and the
/// last reading had blocks for it (`collapse_closed`), else 2^`idle`.
fn waitFor(t: KeptTable) u64 {
    return if ((collapseDue(t) and !keeper.collapse_closed) or t.idle == 0) 1 else @as(u64, 1) << @intCast(t.idle);
}

/// Make `t`'s next piece huge before the program reaches it, in place of
/// the small fill `plan` holds, and give whether it acted. Never the
/// first piece. Two steps: once the frontier is within `ahead_near` of
/// the piece, it asks for huge pages (`hintAhead`), which commits no
/// memory; once within `ahead_populate`, the keeper faults it in huge
/// (`hugeAhead`). The cases:
///
/// - The program wrote past the tripwire, and the piece that asked is
///   whole: the program faulted it in huge itself. Its frontier is taken
///   as the piece's start, and the keeper reads for the program in it
///   from then on (`pending`).
/// - The frontier lies more than `ahead_near` before the next piece, and
///   the plan's fill would cross into it: the fill stops at the piece's
///   start, and the keeper reads for the program `ahead_near` before it
///   (`pending`).
/// - It lies within `ahead_near`, and more than `ahead_populate`: the
///   piece asks for huge pages, and the fill goes no further than its
///   start; reaching the start, the keeper reads for the program
///   `ahead_populate` before it.
/// - It lies within `ahead_populate`: the rest of the frontier's piece is
///   filled small, and the next faulted in huge.
/// - Nothing past the tripwire, as a look sees no writes in pages already
///   resident, and the cache line the keeper reads for is written
///   (`aheadProbe`): `ahead_near` before `filled`'s end (three quarters
///   into the last piece made huge, or in the small pages filled up to
///   the next), and the piece at `filled` asks; or `ahead_populate`
///   before it, once it asked, and it is faulted in huge.
///
/// Only while no failure's back-off runs and a reading has free 2 MiB
/// blocks for it (`aheadOpen`); otherwise the plan's small fill runs. A
/// piece faulted in counts 2 MiB against the turn's fill
/// (`keep_fill_most`): once the turn has filled that, the piece asks and
/// waits for a later turn. A piece that fell back to small pages is
/// wholly resident, and collapsed later as any.
fn keepAhead(t: KeptTable, look: Look, plan: Plan, n: *KeptTable, turn: *Turn) bool {
    if (builtin.is_test and !aheads_for_test) return false;
    if (builtin.os.tag != .linux and !builtin.is_test) return false;
    var b: usize = undefined;
    var small_from: usize = 0;
    if (look.lead == 0) {
        if (!t.pending or t.filled < huge_page) return false;
        if (t.filled + huge_page > t.len) {
            // No piece left past `filled`: nothing to read for, and the
            // tripwire finds the program's writes in the rest.
            n.pending = false;
            return false;
        }
        // Read `ahead_near` before the next piece, three quarters into a
        // piece made huge, or in the small pages filled up to it; once
        // the piece asks, `ahead_populate` before it. A miss leaves the
        // Table idle (`planTable`), as does a hit while pieces may not be
        // made huge ahead (`aheadOpen`); a hit that acts has it looked at
        // next turn.
        const hinted = t.hint == t.filled;
        const probe = t.filled - (if (hinted) ahead_populate else ahead_near);
        if (!aheadProbe(t.start + probe)) return false;
        keeper.stats.probes_hit += 1;
        n.written = @max(n.written, probe);
        b = t.filled;
        small_from = b;
        if (!hinted) {
            if (!aheadOpen(turn.now)) return false;
            n.idle = 0;
            hintAhead(t.start, b, n);
            return true;
        }
    } else {
        if (t.hint != 0 and n.written == t.hint + huge_page) {
            // The program reached the piece that asks before the keeper
            // faulted it in, and faulted it in huge itself: a look sees
            // it whole, and its frontier lies somewhere inside.
            keeper.stats.reached += 1;
            n.hint = 0;
            n.written = t.hint;
            n.filled = t.hint + huge_page;
            n.pending = true;
            return true;
        }
        if (n.written > t.hint) n.hint = 0;
        if (look.past) return false;
        // No fill planned: nothing to do, unless the turn has filled its
        // 2 MiB, and the next piece may still ask.
        if (plan.fill_to <= plan.fill_from and turn.fill_left > 0) return false;
        const w = n.written;
        b = std.mem.alignForward(usize, w, huge_page);
        if (b < huge_page or b + huge_page > t.len) return false;
        if (b - w > ahead_near) {
            // A fill that would cross into the next piece stops at its
            // start, and the keeper reads for the program before it.
            if (plan.fill_to <= b) return false;
            keepFill(t.start + w, b - w);
            turn.fill_left -|= b - w;
            keeper.stats.fill_bytes += b - w;
            n.filled = b;
            n.pending = true;
            return true;
        }
        if (b - w > ahead_populate) {
            // Within `ahead_near`: the next piece asks for huge pages,
            // and the fill goes no further than its start.
            if (n.hint != b) {
                if (!aheadOpen(turn.now)) return false;
                hintAhead(t.start, b, n);
            }
            const to = @max(w, @min(plan.fill_to, b));
            if (to > w) {
                keepFill(t.start + w, to - w);
                turn.fill_left -|= to - w;
                keeper.stats.fill_bytes += to - w;
            }
            n.filled = to;
            n.pending = to == b;
            return true;
        }
        small_from = w;
    }
    if (b + huge_page > t.len) return false;
    if (!aheadOpen(turn.now)) return false;
    n.idle = 0;
    if (turn.fill_left == 0) {
        // The turn has filled its 2 MiB: the piece asks, if it has not,
        // and is faulted in at a later turn, by the keeper or the program.
        keeper.stats.ahead_deferred += 1;
        if (n.hint != b) hintAhead(t.start, b, n);
        return true;
    }
    if (b > small_from) {
        keepFill(t.start + small_from, b - small_from);
        keeper.stats.fill_bytes += b - small_from;
    }
    turn.fill_left -|= b - small_from + huge_page;
    const piece = b / huge_page;
    const asked = n.hint == b;
    n.hint = 0;
    n.advised = true;
    n.filled = b + huge_page;
    switch (hugeAhead(t.start + b, turn.now, asked)) {
        .huge => {
            n.markHuge(piece, true);
            n.pending = true;
        },
        .small => {
            // Fell back: collapsed later as any, though it asked first.
            n.markHuge(piece, false);
            n.pending = false;
        },
    }
    return true;
}

/// The piece at offset `b` of the Table at `start` asks for huge pages
/// (`MADV_HUGEPAGE`), which commits no memory: the keeper faults it in
/// once the frontier is within `ahead_populate` of it (`hugeAhead`), or
/// the program's first write there faults it in huge itself; either way
/// it is never collapsed.
fn hintAhead(start: usize, b: usize, n: *KeptTable) void {
    keeper.stats.hints += 1;
    n.hint = b;
    n.advised = true;
    n.markHuge(b / huge_page, true);
    if (builtin.is_test) if (keep_fake_for_test != null) {
        if (ahead_hook_for_test) |hook| hook();
        return;
    };
    _ = std.os.linux.madvise(@ptrFromInt(start + b), huge_page, std.os.linux.MADV.HUGEPAGE);
}

/// Whether a piece may be made huge ahead now: no failure's back-off
/// runs, and a reading taken now has free 2 MiB blocks for it and
/// `huge_floor` more (`collapseFree`).
fn aheadOpen(now: i96) bool {
    const k = keeper;
    if (now < k.ahead_after) {
        k.stats.ahead_closed += 1;
        return false;
    }
    if (!collapseFree()) {
        k.stats.ahead_closed += 1;
        return false;
    }
    return true;
}

/// Whether the program has written the cache line at `p`, in a page the
/// keeper made resident, zero until written: any of its words not zero.
/// A Table whose slots hold zeros there reads unwritten, and its program
/// faults on into the next piece's small pages, which the keeper's looks
/// then follow.
fn aheadProbe(p: usize) bool {
    if (builtin.is_test) if (keep_fake_for_test) |f| return f.wrote[f.pageOf(p)];
    const line: [*]const volatile u64 = @ptrFromInt(p);
    var any: u64 = 0;
    for (0..8) |i| any |= line[i];
    return any != 0;
}

/// How a piece made huge ahead went: huge, or small (it fell back).
const Ahead = enum { huge, small };

/// Make the 2 MiB piece at `p` a huge page now, on the keeper's thread:
/// ask for huge pages for it (`MADV_HUGEPAGE`), unless it `asked`
/// already (`hintAhead`), and fault it in (`MADV_POPULATE_WRITE`), one
/// huge fault that zeroes it. A piece that asked may have been faulted
/// in by the program first, which the populate then leaves as it is;
/// `stats.late` counts those. It fell back to small pages where the
/// host's count of huge faults fallen back rose meanwhile
/// (`hugeFallbacks`), and then no piece is made huge ahead for a
/// back-off (`aheadFailed`); one that took longer than `ahead_slow_ns`
/// is huge but backs off the same. A fast success resets the back-off to
/// its least.
fn hugeAhead(p: usize, now: i96, asked: bool) Ahead {
    const k = keeper;
    k.stats.ahead_tries += 1;
    if (builtin.is_test) if (keep_fake_for_test) |f| {
        if (ahead_hook_for_test) |hook| hook();
        f.mark(p - f.base, p - f.base + huge_page);
        f.aheads += 1;
        if (f.ahead_small) return aheadFailed(now);
        k.stats.ahead_huge += 1;
        k.ahead_backoff = ahead_backoff_least;
        return .huge;
    };
    const linux = std.os.linux;
    const before = hugeFallbacks();
    const t0 = monoNs();
    if (asked) {
        var v: [1]u8 = undefined;
        if (linux.mincore(@ptrFromInt(p), std.heap.pageSize(), &v) == 0 and v[0] & 1 != 0) k.stats.late += 1;
    } else _ = linux.madvise(@ptrFromInt(p), huge_page, linux.MADV.HUGEPAGE);
    _ = linux.madvise(@ptrFromInt(p), huge_page, madv_populate_write);
    const took = monoNs() -| t0;
    const after = hugeFallbacks();
    k.stats.ahead_ns += took;
    k.stats.ahead_ns_max = @max(k.stats.ahead_ns_max, took);
    const fell = before != null and after != null and after.? > before.?;
    if (fell) return aheadFailed(now);
    k.stats.ahead_huge += 1;
    if (took > ahead_slow_ns) {
        // Huge, but slow, as one that compacted: back off all the same.
        k.ahead_after = now + k.ahead_backoff;
        k.ahead_backoff = @min(2 * k.ahead_backoff, ahead_backoff_most);
    } else k.ahead_backoff = ahead_backoff_least;
    return .huge;
}

/// A piece made huge ahead fell back to small pages: no piece is made
/// huge ahead for the back-off, which doubles, up to
/// `ahead_backoff_most`.
fn aheadFailed(now: i96) Ahead {
    const k = keeper;
    k.stats.ahead_small += 1;
    k.ahead_after = now + k.ahead_backoff;
    k.ahead_backoff = @min(2 * k.ahead_backoff, ahead_backoff_most);
    return .small;
}

/// The monotonic clock, in nanoseconds; 0 if it cannot be read. Only
/// the keeper reads it, and the keeper runs only on Linux; elsewhere it
/// is 0, so the allocator's tests compile on every host.
fn monoNs() u64 {
    if (comptime builtin.os.tag != .linux) return 0;
    var ts: std.os.linux.timespec = undefined;
    if (std.os.linux.clock_gettime(.MONOTONIC, &ts) != 0) return 0;
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

/// The 2 MiB huge faults of the host that have fallen back to small
/// pages since it started (Linux 6.9 and later), or null.
fn hugeFallbacks() ?u64 {
    var buf: [32]u8 = undefined;
    const text = readSmallFile("/sys/kernel/mm/transparent_hugepage/hugepages-2048kB/stats/anon_fault_fallback", &buf);
    return std.fmt.parseInt(u64, std.mem.trimEnd(u8, text, "\n"), 10) catch null;
}

/// Say what the keeper did, on standard error, as the program ends with
/// `RIG_SCHED_STATS=1` (`sched.tearDown`, `sched.stopMonitor`): its
/// turns and the Tables they looked at, the pieces it tried to make huge
/// ahead, those made huge and those that fell back, the tries a back-off
/// or a reading closed, the time the tries took and the longest, the
/// reads that found the program's writes, the pieces that asked, those
/// the program had begun to fault in as the keeper populated them
/// (`late`) and those it faulted in whole before the keeper looked again
/// (`reached`), those left to a later turn by the fill budget, the
/// collapses, and the bytes filled small.
pub fn keepReport() void {
    if (builtin.os.tag != .linux) return;
    const s = keeper.stats;
    var buf: [400]u8 = undefined;
    const heap_line = std.fmt.bufPrint(&buf, "rig: heap keeper: segments={d} unkept={d} huge={d} failed={d} refused={d} small={d} fill_kb={d}\n", .{ segments_kept.load(.monotonic), segments_unkept.load(.monotonic), s.seg_huge, s.seg_failed, s.seg_refused, s.seg_small, s.seg_fill_bytes >> 10 }) catch return;
    _ = std.posix.system.write(2, heap_line.ptr, heap_line.len);
    const line = std.fmt.bufPrint(&buf, "rig: keeper: turns={d} looks={d} ahead tries={d} huge={d} small={d} closed={d} us={d} max_us={d} probes={d} hints={d} late={d} reached={d} deferred={d} collapses={d} fill_kb={d}\n", .{ s.turns, s.looks, s.ahead_tries, s.ahead_huge, s.ahead_small, s.ahead_closed, s.ahead_ns / 1000, s.ahead_ns_max / 1000, s.probes_hit, s.hints, s.late, s.reached, s.ahead_deferred, s.collapses, s.fill_bytes >> 10 }) catch return;
    _ = std.posix.system.write(2, line.ptr, line.len);
}

/// What a look at a kept Table found past its tripwire (`filled`): the
/// bytes from it to the end of the last resident page it saw, which the
/// program wrote, and whether they hold a gap or more may lie past them
/// (`past`): a Table written out of order, or one written past what a
/// look reads.
const Look = struct { lead: usize, past: bool = false };

/// Look at `t`'s pages past what it has filled: its tripwire first, one
/// page, which most looks find untouched; if the program has written
/// it, a piece at a time past it (`mincore`, a byte a page), up to
/// `keep_windows_most` pieces, to the first page not resident, or, past
/// a gap, to the last that is.
fn lookAt(t: KeptTable) Look {
    if (t.filled >= t.len) return .{ .lead = 0 };
    const page = std.heap.pageSize();
    var vec: [huge_page / 4096]u8 = undefined;
    if (!keepResident(t.start + t.filled, page, vec[0..1]) or vec[0] & 1 == 0) return .{ .lead = 0 };
    var lead: usize = 0;
    for (0..keep_windows_most) |_| {
        const from = t.filled + lead;
        const len = @min(huge_page, t.len - from);
        if (len == 0) return .{ .lead = lead };
        const pages = len / page;
        if (!keepResident(t.start + from, len, vec[0..pages])) return .{ .lead = lead, .past = true };
        var run: usize = 0;
        while (run < pages and vec[run] & 1 != 0) run += 1;
        if (run == pages) {
            lead += len;
            continue;
        }
        var last: ?usize = null;
        for (vec[run..pages], run..) |v, i| if (v & 1 != 0) {
            last = i;
        };
        const l = last orelse return .{ .lead = lead + run * page };
        return .{ .lead = lead + (l + 1) * page, .past = true };
    }
    return .{ .lead = lead, .past = true };
}

/// What the keeper does for one Table in a turn: the bytes it fills
/// ahead, from `fill_from` to `fill_to` (offsets), the piece it may
/// collapse, and the Table as it then stands.
const Plan = struct { next: KeptTable, fill_from: usize = 0, fill_to: usize = 0, collapse: ?usize = null };

/// The keeper's plan for `t` in turn `turn`, from a look at it
/// (`lookAt`), with `fill_left` bytes left to fill this turn and pages
/// of `page` bytes:
///
/// - Untouched past its tripwire: nothing to fill, and it is looked at
///   again in 2, 4, then every 8 turns (`keep_idle_most`), its step halved
///   each time; every other turn while its next piece asks and the keeper
///   reads before it for the program's writes (`keep_idle_asked`).
/// - Written past it: the frontier moves to the end of what the look
///   found, and it is filled ahead from there by a step (`stepFor`),
///   doubled when the program wrote past the tripwire's own page, as it
///   outran the keeper. Where the look found a gap, the Table is written
///   out of order, or where it may lie past what was looked at, nothing
///   is filled: the keeper fills only ahead of a dense run, and where it
///   falls behind the program faults its pages itself.
/// - Its next piece to collapse (`collapseDue`), which keeps it due
///   next turn (`waitFor`).
fn planTable(t: KeptTable, look: Look, fill_left: usize, turn: u64, page: usize) Plan {
    var n = t;
    var plan: Plan = .{ .next = undefined };
    if (look.lead == 0) {
        // While its next piece asks, the keeper reads 32 KiB before it
        // (`aheadProbe`), which leaves little time: every other turn.
        const most: u8 = if (!t.pending) keep_idle_most else if (t.hint == t.filled) keep_idle_asked else keep_idle_pending;
        n.idle = @min(t.idle + 1, most);
        n.boost = t.boost -| 1;
    } else {
        n.idle = 0;
        if (look.lead > page) n.boost = @min(t.boost + 1, keep_boost_most);
        n.written = t.filled + look.lead;
        n.filled = n.written;
        n.seen = turn;
        // What it was written by a turn since the keeper last saw it move,
        // twice over: the fill then reaches past the next turn's writes.
        const rate = (n.written -| t.written) / @max(1, turn -| t.seen);
        const step = if (n.written < huge_page) firstStep(n.written, rate, page) else @min(@max(stepFor(n.written, n.boost, page), std.mem.alignForward(usize, 2 * rate, page)), huge_page);
        if (!look.past and n.written < t.len) {
            const to = @min(t.len, n.written + @min(step, fill_left));
            if (to > n.written) {
                plan.fill_from = n.written;
                plan.fill_to = to;
                n.filled = to;
            }
        }
    }
    if (collapseDue(n)) plan.collapse = n.collapsed;
    n.due = turn + waitFor(n);
    plan.next = n;
    return plan;
}

/// How far ahead of what a Table has written the keeper fills it: an
/// eighth of what it has written, at least `keep_step_least` and at most
/// `keep_step_most`, so a Table holds no more than that unwritten (one
/// asking for huge pages held up to 2 MiB), doubled `boost` times for a
/// Table that outruns it, up to 2 MiB; whole pages of `page` bytes.
fn stepFor(written: usize, boost: u8, page: usize) usize {
    const base = std.mem.alignForward(usize, std.math.clamp(written / 8, keep_step_least, keep_step_most), page);
    return @min(base << @intCast(boost), huge_page);
}

/// The step in a Table's first piece, where most of Trig's Tables stop,
/// so what the keeper fills there and the program never writes stays
/// small: none below `first_fill_from` written, then an eighth of what is
/// written, at most `first_step_most`, or the rate seen per turn, at most
/// twice that, with no boost; whole pages of `page` bytes.
fn firstStep(written: usize, rate: usize, page: usize) usize {
    if (written < first_fill_from) return 0;
    const base = std.mem.alignForward(usize, std.math.clamp(written / 8, keep_step_least, first_step_most), page);
    return @max(base, @min(std.mem.alignForward(usize, rate, page), 2 * first_step_most));
}
const first_fill_from: usize = 64 << 10;
const first_step_most: usize = 32 << 10;

/// Whether the 2 MiB piece at `at` is wholly resident.
fn wholeResident(at: usize) bool {
    const pages = huge_page / std.heap.pageSize();
    var vec: [huge_page / 4096]u8 = undefined;
    if (!keepResident(at, huge_page, vec[0..pages])) return false;
    for (vec[0..pages]) |v| if (v & 1 == 0) return false;
    return true;
}

/// Whether a piece may be collapsed now: Linux has free 2 MiB blocks
/// for it and `huge_floor` more, by a reading taken now (`hugeFreeFor`):
/// a collapse that finds none compacts memory, whatever `defrag` says,
/// and at a reading at the floor the pieces stay small. Such a reading
/// also withdraws the advice of the ranges that asked (`withdrawHuge`),
/// which leaves the kept Tables' regions as they are.
fn collapseFree() bool {
    if (builtin.is_test) if (keep_fake_for_test) |f| if (f.blocks) |b| return b >= 1 + huge_floor;
    return hugeFreeFor(1);
}

/// Which pages of the `len` bytes at `p` are resident (`mincore`), a
/// byte each in `vec`; false if the system does not say.
fn keepResident(p: usize, len: usize, vec: []u8) bool {
    if (builtin.is_test) if (keep_fake_for_test) |f| return f.residentIn(p, len, vec);
    if (builtin.os.tag != .linux) return false;
    return std.os.linux.mincore(@ptrFromInt(p), len, vec.ptr) == 0;
}

/// Fault in the `len` bytes at `p` for writing, small pages, as the
/// program's writes would. A refusal (a kernel before 5.14) leaves them
/// to fault in as they are written.
fn keepFill(p: usize, len: usize) void {
    if (builtin.is_test) if (keep_fake_for_test) |f| return f.fill(p, len);
    if (builtin.os.tag != .linux) return;
    _ = std.os.linux.madvise(@ptrFromInt(p), len, madv_populate_write);
}

/// How a collapse went: done, refused for good (`EINVAL`), or failed
/// this time (no huge page to be had, or a page busy).
const Collapse = enum { done, refused, failed };

/// Make the 2 MiB piece at `p` a huge page (`MADV_COLLAPSE`).
fn keepCollapse(p: usize) Collapse {
    if (builtin.is_test) if (collapse_hook_for_test) |hook| hook();
    if (builtin.is_test) if (keep_fake_for_test) |f| return f.collapse(p);
    if (builtin.os.tag != .linux) return .refused;
    return switch (std.os.linux.errno(std.os.linux.madvise(@ptrFromInt(p), huge_page, madv_collapse))) {
        .SUCCESS => .done,
        .INVAL => .refused,
        else => .failed,
    };
}

/// Give back the range of a kept Table dropped while the keeper worked
/// on it (`forgetKept`).
fn giveKeptBack(at: usize, taken: usize, advised: bool) void {
    if (builtin.is_test) if (keep_fake_for_test) |f| {
        f.given_back = at;
        f.given_back_advised = advised;
        return;
    };
    giveTableBack(at, taken, advised);
}

/// Test only: what a test calls as a collapse begins, and the pages the
/// keeper's system calls see in its place (`FakePages`). Never in a split
/// build, so plain variables.
var collapse_hook_for_test: ?*const fn () void = null;
/// Test only: what a test calls as a piece asks for huge pages or is
/// made huge ahead, in the fake's place (`hintAhead`, `hugeAhead`).
var ahead_hook_for_test: ?*const fn () void = null;
/// Test only: whether a heap's new segments may be kept
/// (`keepSegmentSlot`), which the allocator's other tests leave off, as
/// it changes how every test's segments fault.
var keeps_segments_for_test: bool = false;
/// Test only: whether `startKeeper` keeps Tables, which the scheduler's
/// tests leave off, as it changes where every test's Tables lie.
var keeps_for_test: bool = false;
var keep_fake_for_test: ?*FakePages = null;
/// Test only: whether the keeper makes pieces huge ahead (`keepAhead`),
/// which the tests of its small fill and its collapses leave off.
var aheads_for_test: bool = false;
/// Test only: whether the keeper leaves a kept Table's first piece small
/// (`piece0_small`), as outside the tests; the tests of its collapses
/// leave it off.
var piece0_small_for_test: bool = false;

/// Test only: the pages `FakePages` holds, 256 MiB of 4 KiB pages.
const fake_pages = 1 << 16;

/// Test only: a Table's pages, from `base`, as the keeper's system calls
/// would find them: which are resident, what it filled and collapsed,
/// the free 2 MiB blocks a reading finds (null: read /proc/buddyinfo as
/// `hugeFreeFor` does), and the range it gave back.
const FakePages = struct {
    base: usize,
    resident: [fake_pages]bool = @splat(false),
    /// The pages the program has written, which `aheadProbe` reads.
    wrote: [fake_pages]bool = @splat(false),
    blocks: ?usize = 64,
    filled: usize = 0,
    collapses: usize = 0,
    collapsed_at: [16]usize = @splat(0),
    refuse: bool = false,
    given_back: ?usize = null,
    /// Whether the range given back is mapped afresh (`advised`).
    given_back_advised: bool = false,
    /// The pieces made huge ahead, and whether they fall back.
    aheads: usize = 0,
    /// The pages handed out of a kept segment at `base`, which
    /// `segmentUsed` reads, or null: a real segment.
    segment_used: ?usize = null,
    ahead_small: bool = false,

    fn pageOf(f: *const FakePages, p: usize) usize {
        return (p - f.base) / std.heap.pageSize();
    }

    fn residentIn(f: *const FakePages, p: usize, len: usize, vec: []u8) bool {
        const first = f.pageOf(p);
        for (vec[0 .. len / std.heap.pageSize()], first..) |*v, i| v.* = @intFromBool(f.resident[i]);
        return true;
    }

    /// The program writes `from` to `to`, offsets.
    fn write(f: *FakePages, from: usize, to: usize) void {
        const page = std.heap.pageSize();
        for (from / page..std.mem.alignForward(usize, to, page) / page) |i| f.wrote[i] = true;
        f.mark(from, to);
    }

    fn mark(f: *FakePages, from: usize, to: usize) void {
        const page = std.heap.pageSize();
        for (from / page..std.mem.alignForward(usize, to, page) / page) |i| f.resident[i] = true;
    }

    fn fill(f: *FakePages, p: usize, len: usize) void {
        f.mark(p - f.base, p - f.base + len);
        f.filled += len;
    }

    fn collapse(f: *FakePages, p: usize) Collapse {
        if (f.refuse) return .refused;
        if (f.collapses < f.collapsed_at.len) f.collapsed_at[f.collapses] = (p - f.base) / huge_page;
        f.collapses += 1;
        return .done;
    }
};

/// Test only: keep a Table of `len` bytes at `start`, as `reserveKept`
/// does, without a range of the regions; false if `kept_max` are kept.
fn keepForTest(start: usize, len: usize) bool {
    const k = keeper;
    tables_lock.lock();
    defer tables_lock.unlock();
    for (&k.tables, 0..) |*t, i| if (!t.used) {
        t.* = .{ .start = start, .len = len, .used = true };
        k.high = @max(k.high, i + 1);
        return true;
    };
    return false;
}

/// Test only: the keeper's record of the Table at `start`.
fn keptForTest(start: usize) ?KeptTable {
    tables_lock.lock();
    defer tables_lock.unlock();
    for (keeper.tables[0..keeper.high]) |t| if (t.used and t.start == start) return t;
    return null;
}

/// Test only: forget the Table at `start`, as `unreserveTable` does.
fn forgetForTest(start: usize) Forgot {
    tables_lock.lock();
    defer tables_lock.unlock();
    return forgetKept(start);
}

/// Test only: turns of the keeper from `now`, a millisecond and more
/// apart, so each may collapse; gives the time after them.
fn keepTurnsForTest(now: i96, turns: usize) i96 {
    var t = now;
    for (0..turns) |_| {
        t += collapse_gap_ns;
        keepTurn(t);
    }
    return t;
}

// -----------------------------------------------------------------------------
// Kept segments: a heap's pieces made huge once full
// -----------------------------------------------------------------------------

/// A segment of small blocks the keeper makes huge a piece at a time,
/// once its heap has handed out every page of the piece
/// (`keepSegments`). `at` is the segment, 0 for a free slot, or 1 while a
/// heap takes the slot and writes the segment's header; the rest only
/// the keeper reads and writes, and it clears them before it frees the
/// slot.
const KeptSegment = struct {
    at: std.atomic.Value(usize) = .init(0),
    /// Its pages below this one the keeper has faulted in.
    populated: usize = 0,
    /// For each piece, the keeper's turn that first saw it full, or 0;
    /// and whether it is huge or stays small for good.
    full_at: [pieces_per_segment]u64 = @splat(0),
    done: [pieces_per_segment]bool = @splat(false),
    fails: u8 = 0,
};
const pieces_per_segment = segment_size / huge_page;
const pages_per_piece = huge_page / page_size;

/// The segments kept at most: one is each heap's current segment and a
/// few retired ones whose last piece waits out its lag, so Trig's 48
/// workers on burst keep about 60. Past it, a segment asks for huge pages
/// as it is mapped.
const kept_segments_max = 256;
var kept_segments_var: [kept_segments_max]KeptSegment = @splat(.{});
const kept_segments = split.cell(&kept_segments_var, "alloc.kept_segments");
/// The segments kept, and those mapped while the keeper kept segments
/// that found no slot.
var segments_kept_var: std.atomic.Value(u64) = .init(0);
const segments_kept = split.cell(&segments_kept_var, "alloc.segments_kept");
var segments_unkept_var: std.atomic.Value(u64) = .init(0);
const segments_unkept = split.cell(&segments_unkept_var, "alloc.segments_unkept");

/// How far past its heap's `used` the keeper faults a kept segment's
/// pages in each turn: two pages, 128 KiB, so the heap seldom faults
/// one itself, and the segment holds at most that unwritten.
const heap_ahead_pages = 2;
/// The bytes of kept segments the keeper faults in a turn, in all, apart
/// from the Tables' `keep_fill_most`: a heap hands out about a page a
/// millisecond at most in Trig's checks.
const heap_fill_most: usize = 1 << 20;
/// Turns a piece waits, full, before the keeper collapses it: its
/// classes' last pages, handed out just before it filled, are carved
/// meanwhile, and a collapse stops every access to the piece it copies.
const heap_lag_turns = 4;

/// A slot for a segment a heap is about to map, while the keeper keeps
/// segments: in a program whose monitor keeps Tables (`keepsTables`),
/// while no collapse was refused. Null where the segment asks for huge
/// pages as it is mapped, today's rule: no monitor, another mode for
/// huge pages, the Mac, or every slot taken.
fn keepSegmentSlot() ?usize {
    if (builtin.os.tag != .linux) return null;
    if (builtin.is_test and !keeps_segments_for_test) return null;
    if (!keepsTables() or segments_refused.load(.monotonic)) return null;
    for (kept_segments, 0..) |*e, i| {
        // Uncounted: a slot taken for good, not a lock; nothing waits
        // on it.
        if (e.at.cmpxchgStrong(0, 1, .acquire, .monotonic) == null) return i;
    }
    _ = segments_unkept.fetchAdd(1, .monotonic);
    return null;
}

/// The segment at `at`, its header written, takes its slot.
fn keepSegment(slot: usize, at: usize) void {
    _ = segments_kept.fetchAdd(1, .monotonic);
    kept_segments[slot].at.store(at, .release);
}

/// The keeper's work on kept segments in a turn (`keepTurn`): for each,
/// its pages faulted in up to `heap_ahead_pages` past what its heap has
/// handed out (`Segment.used`), within `heap_fill_most` a turn; and each
/// piece whose pages are all handed out, `heap_lag_turns` after it
/// filled, made huge, as the Tables' collapses are: one a turn, none
/// within 2 ms of the last, while a reading has free blocks for it.
/// Before the collapse the piece asks for huge pages, so it is a
/// mapping of its own, and a collapse holds only its lock, not the lock
/// of a mapping every heap's faults take; and so a reading at the floor
/// that withdrew the advice of the segments' region does not refuse it.
/// It has a page table already, so no fault in it takes a huge page.
/// A piece whose collapse fails three times stays small; a refusal stops
/// the keeping of new segments. A segment whose pieces are done frees
/// its slot.
fn keepSegments(turn: *Turn) void {
    const k = keeper;
    for (kept_segments) |*e| {
        const at = e.at.load(.acquire);
        if (at <= 1) continue;
        const used = segmentUsed(at);
        const want = @min(used + heap_ahead_pages, pages_per_segment);
        const pages = @min(want -| e.populated, turn.heap_fill_left / page_size);
        if (pages > 0) {
            keepFill(at + e.populated * page_size, pages * page_size);
            turn.heap_fill_left -= pages * page_size;
            k.stats.seg_fill_bytes += pages * page_size;
            e.populated += pages;
            setSegmentPopulated(at, e.populated);
        }
        for (0..pieces_per_segment) |piece| {
            if (e.done[piece]) continue;
            if (k.collapse_refused) {
                // Linux refuses collapses: the piece stays small.
                e.done[piece] = true;
                k.stats.seg_small += 1;
                continue;
            }
            if (used < (piece + 1) * pages_per_piece) break;
            if (e.full_at[piece] == 0) {
                e.full_at[piece] = k.turn;
                break;
            }
            if (k.turn < e.full_at[piece] + heap_lag_turns or !turn.may_collapse) break;
            turn.may_collapse = false;
            if (!collapseFree()) break;
            turn.collapsed = true;
            const p = at + piece * huge_page;
            adviseForCollapse(p);
            switch (keepCollapse(p)) {
                .done => {
                    e.done[piece] = true;
                    e.fails = 0;
                    k.stats.seg_huge += 1;
                },
                .refused => {
                    e.done[piece] = true;
                    k.stats.seg_refused += 1;
                    k.stats.seg_small += 1;
                    segments_refused.store(true, .monotonic);
                },
                .failed => {
                    k.stats.seg_failed += 1;
                    e.fails += 1;
                    if (e.fails >= keep_fails_most) {
                        e.done[piece] = true;
                        e.fails = 0;
                        k.stats.seg_small += 1;
                    }
                },
            }
            break;
        }
        if (std.mem.allEqual(bool, &e.done, true)) {
            e.* = .{ .at = .init(at) };
            e.at.store(0, .release);
        }
    }
}

/// A collapse of a kept segment's piece was refused: segments mapped
/// from now ask for huge pages as they are mapped.
var segments_refused_var: std.atomic.Value(bool) = .init(false);
const segments_refused = split.cell(&segments_refused_var, "alloc.segments_refused");

/// The pages the heap of the kept segment at `at` has handed out.
fn segmentUsed(at: usize) usize {
    if (builtin.is_test) if (keep_fake_for_test) |f| if (f.segment_used) |u| return u;
    return @atomicLoad(usize, &@as(*Segment, @ptrFromInt(at)).used, .monotonic);
}

fn setSegmentPopulated(at: usize, pages: usize) void {
    if (builtin.is_test) if (keep_fake_for_test) |f| if (f.segment_used != null) return;
    @atomicStore(usize, &@as(*Segment, @ptrFromInt(at)).populated, pages, .monotonic);
}

/// The piece at `p` asks for huge pages just before its collapse.
fn adviseForCollapse(p: usize) void {
    if (builtin.is_test) if (keep_fake_for_test != null) return;
    _ = std.os.linux.madvise(@ptrFromInt(p), huge_page, std.os.linux.MADV.HUGEPAGE);
}

// -----------------------------------------------------------------------------
// What `os.exit` may unmap
// -----------------------------------------------------------------------------

/// A range of address space the exit's teardown unmaps (`sched.tearDown`).
pub const ExitRange = Range;

/// The most ranges `exitRanges` gives: the segments' region in two, and
/// every Tables region, cut in one more piece by each hole.
pub const exit_ranges_max = 2 + table_regions_max + table_holes_max;

/// The address space of this file that holds the program's memory, for
/// `os.exit` to unmap before the process ends: the segments' region up
/// to its next segment, densely written, as `dense` of the ranges (0 or
/// 1), then its rest and each Tables region, whole but for its holes
/// (`table_holes`), which are sparse: the kernel walks even a range
/// never touched as the process ends. Each was mapped once and is never
/// unmapped while the program runs, so no other mapping holds any of its
/// addresses. Read once every thread
/// that could take a segment or a Table has stopped, or under
/// `tables_lock`, by which the Tables regions and holes change, to
/// withdraw their advice for huge pages (`withdrawHuge`).
pub fn exitRanges(out: *[exit_ranges_max]Range) struct { ranges: []Range, dense: usize } {
    var n: usize = 0;
    var dense: usize = 0;
    // `region_end` is set before `region_next` is.
    const next = region_next.load(.acquire);
    if (next > 1 and region_end.* != 0) {
        const start = region_end.* - region_size;
        if (next > start) {
            out[n] = .{ .start = start, .len = next - start };
            n += 1;
            dense = 1;
        }
        if (region_end.* > next) {
            out[n] = .{ .start = next, .len = region_end.* - next };
            n += 1;
        }
    }
    for (table_regions[0..table_region_count.*]) |r| {
        var from = r.start;
        const end = r.start + r.len;
        while (true) {
            // The region's first hole from `from`, which the ranges skip.
            var hole: ?Range = null;
            for (table_holes[0..table_hole_count.*]) |h| {
                if (h.start >= from and h.start < end and (hole == null or h.start < hole.?.start)) hole = h;
            }
            const to = if (hole) |h| h.start else end;
            if (to > from) {
                out[n] = .{ .start = from, .len = to - from };
                n += 1;
            }
            from = (hole orelse break).start + hole.?.len;
        }
    }
    return .{ .ranges = out[0..n], .dense = dense };
}

/// About how many page-table pages the program's segments and Tables
/// hold, and how many MiB of segments: what `os.exit`'s teardown would
/// save, read without a lock (an estimate, to decide whether to try).
pub fn exitWork(span: usize) struct { page_tables: usize, segment_mib: usize } {
    const next = region_next.load(.monotonic);
    const end = @atomicLoad(usize, region_end, .monotonic);
    const used = if (end != 0 and next > end - region_size) next - (end - region_size) -| span_spare.load(.monotonic) else 0;
    return .{ .page_tables = table_live.load(.monotonic) + used / span, .segment_mib = used >> 20 };
}

// -----------------------------------------------------------------------------
// What the program's allocations come to
// -----------------------------------------------------------------------------

/// The bytes of the program's live blocks (each counted at its class's
/// size, or a large block's), the most they have come to, and how many
/// blocks the program has taken. Each heap adds to them what it counted
/// once it is `flush_bytes` bytes or `flush_allocs` blocks away, so they
/// trail each thread by at most that much (`Heap.count`).
///
/// Each sits on a cache line of its own: placed among the runtime's other
/// globals, they shifted those, and a task's spawn ran about 60% slower
/// on Apple cores (bench/tasks), as a line shared by cores that write it
/// would make it.
var total_live_var: std.atomic.Value(isize) align(128) = .init(0);
const total_live = split.cell(&total_live_var, "alloc.total_live");
var total_peak_var: std.atomic.Value(isize) align(128) = .init(0);
const total_peak = split.cell(&total_peak_var, "alloc.total_peak");
var total_allocs_var: std.atomic.Value(u64) align(128) = .init(0);
const total_allocs = split.cell(&total_allocs_var, "alloc.total_allocs");
const flush_bytes: isize = 64 << 10;
const flush_allocs: u32 = 1024;

/// The bytes of blocks a thread took less those it gave back, and the
/// blocks it took.
const Pending = if (counts) struct { bytes: isize = 0, allocs: u32 = 0 } else struct {};

pub const Totals = struct { live: i64, peak: i64, allocs: i64 };

/// The program's totals (`os.memory`), after adding the running thread's
/// own count, so a program on one thread reads them exactly.
pub fn totals() Totals {
    if (!counts) @compileError("os.memory in a program whose Config does not name memory");
    if (heap()) |h| h.flush();
    return .{
        .live = @intCast(total_live.load(.monotonic)),
        .peak = @intCast(total_peak.load(.monotonic)),
        .allocs = @intCast(total_allocs.load(.monotonic)),
    };
}

threadlocal var my_heap_var: ?*Heap = null;
inline fn my_heap() *?*Heap {
    return split.local(&my_heap_var, "alloc.my_heap");
}

/// Whether each heap checks that the thread using it owns it: in safe
/// builds.
const check_owner = std.debug.runtime_safety;

/// One byte per thread, whose address names the thread (`threadToken`).
threadlocal var my_token_var: u8 = 0;
inline fn my_token() *u8 {
    return split.local(&my_token_var, "alloc.my_token");
}

/// The running thread, as the address of its own `my_token`. A fiber
/// may resume on another thread after any switch, and a compiler may
/// reuse a thread-local's address within a function, so every read goes
/// through a call that is never inlined, as `sched.me` does.
noinline fn threadToken() usize {
    return @intFromPtr(my_token());
}

/// In a safe build, panic unless the running thread owns `h`: a heap
/// has no lock, so only its own thread may take from it or give to it.
inline fn mustOwn(h: *const Heap) void {
    if (check_owner and h.owner != threadToken()) owner_lost.*();
}

/// What `mustOwn` does with a heap another thread owns; a test sets it
/// to count instead.
var owner_lost_var: *const fn () void = ownerLost;
pub const owner_lost = split.cell(&owner_lost_var, "alloc.owner_lost");

fn ownerLost() void {
    @branchHint(.cold);
    @panic("rig: a thread used another thread's heap");
}

/// Test only: the running thread's heap, to use as a caller that kept it
/// across a switch would.
pub fn heapForTest() *Heap {
    return heap().?;
}

/// Test only: the check a heap's paths make first (`mustOwn`).
pub fn checkOwnForTest(h: *const Heap) void {
    mustOwn(h);
}

/// What `owner_lost` is but in a test.
pub const owner_lost_default: *const fn () void = ownerLost;

/// Heaps given back by threads that ended, for the next to start.
var spare_heaps_var: std.atomic.Value(?*Heap) = .init(null);
const spare_heaps = split.cell(&spare_heaps_var, "alloc.spare_heaps");
var spare_lock_var: SpinLock = .{};
const spare_lock = split.cell(&spare_lock_var, "alloc.spare_lock");

/// The running thread's heap, made as it first allocates. Never
/// inlined: a fiber may resume on another thread after any switch, and
/// a compiler may reuse a thread-local's address within a function, so
/// a caller that allocated before a switch would go on with the heap of
/// the thread it left (`sched.me`). The fast paths, `alloc` and `free`,
/// read `my_heap` themselves for the same reason never inlined.
noinline fn heap() ?*Heap {
    if (my_heap().*) |h| return h;
    return newHeap();
}

fn newHeap() ?*Heap {
    @branchHint(.cold);
    // A heap a thread that ended gave back, with what it holds.
    spare_lock.lock();
    const spare = spare_heaps.load(.monotonic);
    if (spare) |s| spare_heaps.store(s.next_free, .monotonic);
    spare_lock.unlock();
    if (spare) |s| {
        s.next_free = null;
        if (check_owner) s.owner = threadToken();
        my_heap().* = s;
        return s;
    }
    const bytes = std.posix.mmap(null, std.mem.alignForward(usize, @sizeOf(Heap), std.heap.pageSize()), .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0) catch return null;
    const h: *Heap = @ptrCast(@alignCast(bytes.ptr));
    h.* = .{};
    if (check_owner) h.owner = threadToken();
    my_heap().* = h;
    spare_lock.lock();
    h.all_next = all_heaps.load(.monotonic);
    all_heaps.store(h, .release);
    spare_lock.unlock();
    return h;
}

/// Every heap made, newest first: heaps are never unmapped.
var all_heaps_var: std.atomic.Value(?*Heap) = .init(null);
const all_heaps = split.cell(&all_heaps_var, "alloc.all_heaps");
/// How many heaps are donors (`Heap.donor`).
var donors_var: std.atomic.Value(usize) align(128) = .init(0);
const donors = split.cell(&donors_var, "alloc.donors");

/// A donor's blocks of class `c`, for `h`, whose list ran out and whose
/// page is full: the whole list of the first donor that has any, taken
/// as its own thread would take it (`Heap.remote`). They stay the
/// donor's: freed, each goes back on its list.
fn takeDonated(h: *Heap, c: usize) ?*Block {
    @branchHint(.unlikely);
    var it = all_heaps.load(.acquire);
    while (it) |d| : (it = d.all_next) {
        if (d == h or !d.donor.load(.monotonic) or d.remote[c].load(.monotonic) == null) continue;
        if (d.remote[c].swap(null, .acquire)) |list| return list;
    }
    return null;
}

/// The running thread wakes from the sleep it trimmed its heap in
/// (`trimIdle`): its heap is no longer a donor.
pub fn wakeIdle() void {
    const h = my_heap().* orelse return;
    if (h.donor.load(.monotonic)) {
        h.donor.store(false, .monotonic);
        _ = donors.fetchSub(1, .monotonic);
    }
}

/// The running thread ends: give its heap back for the next thread, so
/// what it holds, and the blocks other threads free into it, are used
/// again.
pub noinline fn threadExit() void {
    const h = my_heap().* orelse return;
    for (&h.outgoing, 0..) |*o, c| o.flush(c);
    if (counts) h.flush();
    my_heap().* = null;
    spare_lock.lock();
    h.next_free = spare_heaps.load(.monotonic);
    spare_heaps.store(h, .monotonic);
    spare_lock.unlock();
}

// -----------------------------------------------------------------------------
// The Allocator interface
// -----------------------------------------------------------------------------

pub const allocator: std.mem.Allocator = .{ .ptr = undefined, .vtable = &vtable };

const vtable: std.mem.Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };

// The fast paths. `alloc` and `free` serve a small block of the common
// sizes, up to `small_table_max` bytes aligned to 8 or less, from and to
// the running thread's own free list, with no call, and leave the rest to
// `allocSlow` and `freeSlow`. They read the thread's heap (`my_heap`)
// themselves, which is safe because neither is ever inlined: the read is
// made in their own frame, never one a caller shares across a fiber
// switch (`heap`), and between it and their last use of the heap they
// call nothing that could switch.
//
// They skip two checks the slow paths make, each always true here:
//
// - The owner check (`mustOwn`): `my_heap` is written only by `newHeap`,
//   which sets the heap's `owner` to the running thread in the same call,
//   and by `threadExit`, to null, and `owner` is written nowhere else; so
//   a heap read from `my_heap`, on the thread that runs on until the read
//   is used, is that thread's. The runtime's own tests keep the check, so
//   the scheduler's test of fibers that move between threads would catch
//   a fast path that used a stale heap.
// - The bounds check on `free[c]`: `c` is a `Class`, whose type bounds it
//   below `free_slots`, the length of `free`.

/// A block of `len` bytes aligned to `alignment`.
noinline fn alloc(_: *anyopaque, len: usize, alignment: std.mem.Alignment, _: usize) ?[*]u8 {
    if (fastClass(len, alignment)) |c| if (my_heap().*) |h| if (h.free[c]) |b| {
        if (builtin.is_test) mustOwn(h);
        const next = b.next;
        h.free[c] = next;
        // The next block of the class, which the next allocation of it
        // reads the link of and its caller then writes: its line is
        // fetched now, so that load does not wait on memory (`prefetchNext`).
        prefetchNext(next);
        if (counts) h.count(@intCast(classSize(c)), 1);
        return @ptrCast(b);
    };
    const p = allocSlow(len, alignment);
    // Its heap's state is whole again: a caller in the program's code
    // may yield here (`sched.settleAt`).
    if (sched.preempting) sched.settleAt(@returnAddress());
    return p;
}

/// Fetch the line of `next`, a free list's new head, for writing, as
/// its allocation reads its link and its caller writes it. A list freed
/// long ago, or taken back from other threads (`Heap.remote`), is cold:
/// its first load missed in every allocation of the class.
inline fn prefetchNext(next: ?*Block) void {
    if (next) |n| @prefetch(n, .{ .rw = .write, .locality = 3, .cache = .data });
}

/// Give back `memory`, a block `alloc` made with `alignment`.
noinline fn free(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, _: usize) void {
    if (fastClass(memory.len, alignment)) |c| if (my_heap().*) |h| {
        const seg = segmentOf(memory.ptr);
        if (seg.heap == h) {
            if (builtin.is_test) mustOwn(h);
            const b = blockOf(memory.ptr);
            b.next = h.free[c];
            h.free[c] = b;
            if (counts) h.count(-@as(isize, @intCast(classSize(c))), 0);
            return;
        }
    };
    freeSlow(memory, alignment);
}

// `segmentOf` and `blockOf` read a small block `alloc` made, which `free`
// and `freeSmall` are given: Zig's checks on their casts are kept in a
// debug build and left out of an optimized one, where the allocator's own
// layout proves them. Both are spelled as the runtime's are.
const proven_checks = builtin.mode == .debug;

/// A fact the allocator relies on in place of a check, asserted in a
/// debug build, as the runtime's `invariant` is.
inline fn invariant(ok: bool) void {
    if (builtin.mode == .debug) std.debug.assert(ok);
}

/// The segment that holds `p`, a small block: segments are aligned to
/// `segment_size`, and a block is never in a segment's first page (its
/// header's), so the address is the segment's and is not zero.
inline fn segmentOf(p: [*]u8) *Segment {
    invariant(@intFromPtr(p) & (segment_size - 1) >= page_size);
    // A block lies past its segment's header, so the segment is not null.
    @setRuntimeSafety(proven_checks);
    return @ptrFromInt(@intFromPtr(p) & ~(segment_size - 1));
}

/// `p`, a small block, as a free-list entry: carved at a multiple of its
/// class's size, every one a multiple of 8, from a page, so aligned for
/// a `Block`.
inline fn blockOf(p: [*]u8) *Block {
    invariant(@intFromPtr(p) % @alignOf(Block) == 0);
    // Every class's size is a multiple of 8 (`classSize`), as is a page.
    @setRuntimeSafety(proven_checks);
    return @ptrCast(@alignCast(p));
}

/// The class of a block the fast paths serve, or null.
inline fn fastClass(len: usize, alignment: std.mem.Alignment) ?Class {
    if (alignment.toByteUnits() > 8 or len > small_table_max) return null;
    return small_table[(len + 7) >> 3];
}

/// What `alloc`'s fast path leaves: a class whose free list is empty, a
/// larger or more aligned block, or a thread with no heap yet.
noinline fn allocSlow(len: usize, alignment: std.mem.Alignment) ?[*]u8 {
    const h = heap() orelse return null;
    if (classOf(len, alignment)) |c| {
        const p = h.alloc(c);
        if (counts) if (p != null) h.count(@intCast(classSize(c)), 1);
        return p;
    }
    if (alignment.toByteUnits() > std.heap.pageSize()) return null;
    const p = allocLargeFrom(h, len, alignment.toByteUnits(), null);
    if (counts) if (p != null) h.count(@intCast(largeSize(len)), 1);
    return p;
}

/// A block for a record of the runtime's own, a task's (`sched.spawn`),
/// as `alloc` gives one, or null: from the running thread's heap, and
/// outside the program's counts (`counts`), which are of what the
/// program holds. Typed with its alignment, so its caller casts it to
/// the record with no check: a class is taken from the size table only
/// at an alignment of 8 or less, every class's size a multiple of 8
/// (`classSize`), and past it by `classAligned`, whose class's size is a
/// multiple of the alignment, at most a page; a class's blocks are carved
/// at multiples of its size from a page (`allocFrom`), and its free,
/// remote, and donated lists hold its blocks alone; a large block is
/// aligned by `allocLargeFrom`. A record's size and alignment are its
/// type's, so its class is found at compile time: no lookup at a spawn
/// (`classAligned` took 2.3% of bench/tasks spawn's cycles on pup at
/// twelve workers).
pub noinline fn allocRecord(comptime len: usize, comptime alignment: std.mem.Alignment) ?[*]align(alignment.toByteUnits()) u8 {
    const class = comptime classOf(len, alignment);
    // The class's free list first, read here as `alloc`'s fast path reads
    // it: this call is never inlined, so the heap is this thread's.
    if (class) |c| if (my_heap().*) |h| if (h.free[c]) |b| {
        if (builtin.is_test) mustOwn(h);
        h.free[c] = b.next;
        invariant(@intFromPtr(b) % alignment.toByteUnits() == 0);
        @setRuntimeSafety(proven_checks);
        return @ptrCast(@alignCast(b));
    };
    const h = heap() orelse return null;
    const p = if (class) |c| h.alloc(c) else if (alignment.toByteUnits() > std.heap.pageSize()) null else allocLargeFrom(h, len, alignment.toByteUnits(), null);
    invariant(@intFromPtr(p) % alignment.toByteUnits() == 0);
    @setRuntimeSafety(proven_checks);
    return @alignCast(p);
}

/// The running thread is a worker started ahead of the work
/// (`sched.startAhead`): its heap's first segment, if it has none yet,
/// keeps small pages for its first 2 MiB and asks for huge pages for its
/// second (`firstHalfSmall`). The worker takes that segment before it
/// looks for work (`sched.takeFirstSegment`), so the fault of its first
/// page lands off the work's path, and a worker that never runs a task
/// holds a few small pages of it, not a 2 MiB huge page: a program of
/// two tasks on twelve workers held 22 MiB more without this
/// (docs/history/records/2026-11/early-memory/). A worker that runs
/// many tasks writes past the first 2 MiB into huge pages, and its later
/// segments ask for them whole. On Linux; elsewhere it marks the heap
/// and changes nothing.
pub fn startSmall() void {
    const h = heap() orelse return;
    if (h.segment == null and h.taken == 0) h.start_small = true;
}

/// Give back `p`, a block of `len` bytes `allocRecord` made with
/// `alignment`, on any thread: one that did not make it gives it back to
/// its heap (`Heap.freeSmall`). Its class is found at compile time, as
/// `allocRecord`'s is.
pub noinline fn freeRecord(p: [*]u8, comptime len: usize, comptime alignment: std.mem.Alignment) void {
    const h = heap() orelse return;
    if (comptime classOf(len, alignment)) |c| return h.freeSmall(p, c);
    freeLarge(h, p, len);
}

/// Test only: whether `p` is a small block of the running thread's heap.
pub fn ownSmallForTest(p: [*]u8) bool {
    const at = @intFromPtr(p);
    if (at >= region_end.* or at + region_size < region_end.*) return false;
    return segmentOf(p).heap == heap().?;
}

/// A block of `len` bytes, all zero, as `alloc` gives one, or null: a
/// block carved afresh or mapped afresh is zero already and is not
/// written, so its pages stay untouched until the program writes them,
/// as `calloc`'s do; one reused is zeroed (`List.filled` of a zero).
pub noinline fn allocZeroed(len: usize, alignment: std.mem.Alignment) ?[*]u8 {
    const h = heap() orelse return null;
    var fresh = false;
    const p = if (classOf(len, alignment)) |c| blk: {
        const q = h.allocFrom(c, &fresh) orelse return null;
        if (counts) h.count(@intCast(classSize(c)), 1);
        break :blk q;
    } else blk: {
        if (alignment.toByteUnits() > std.heap.pageSize()) return null;
        const q = allocLargeFrom(h, len, alignment.toByteUnits(), &fresh) orelse return null;
        if (counts) h.count(@intCast(largeSize(len)), 1);
        break :blk q;
    };
    if (!fresh) @memset(p[0..len], 0);
    // Its heap's state is whole again: a caller in the program's code
    // may yield here (`sched.settleAt`).
    if (sched.preempting) sched.settleAt(@returnAddress());
    return p;
}

fn resize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, _: usize) bool {
    const old = classOf(memory.len, alignment);
    const new = classOf(new_len, alignment);
    if (old) |c| return new != null and new.? == c;
    if (new != null) return false;
    return largeSize(memory.len) == largeSize(new_len);
}

// -----------------------------------------------------------------------------
// Runs of the executable mapped into a List
// -----------------------------------------------------------------------------

/// The fewest bytes of an embedded run `List.extend_from_bytes` maps
/// rather than copies (`mapRun`): below it the copy costs less than the
/// system call, and the free and grow tests below look only at blocks this
/// large, so a smaller one never pays for them.
pub const map_min: usize = 64 << 10;

/// The mapped runs a program may hold at once; a run past them is copied.
const map_spans_max = 256;

var mapped_lock_var: SpinLock = .{};
const mapped_lock = split.cell(&mapped_lock_var, "alloc.mapped_lock");
/// The mappings `mapRun` made, each from its page to the run's end.
var mapped_spans_var: [map_spans_max]Range = undefined;
const mapped_spans = split.cell(&mapped_spans_var, "alloc.mapped_spans");
var mapped_count_var: std.atomic.Value(usize) = .init(0);
const mapped_count = split.cell(&mapped_count_var, "alloc.mapped_count");

/// The executable's own file, opened once, read-only, and where the
/// read-only parts of its running image lie in it: `fd` is -2 before the
/// first run and -1 where it cannot be read.
const ExeFile = struct {
    fd: i32 = -2,
    loads: [max_loads]Load = undefined,
    load_count: usize = 0,
};
/// A read-only part of the running image the file holds whole: `len`
/// bytes from `addr`, which are the file's from `offset` (a `PT_LOAD`
/// without `PF_W` on Linux, an `LC_SEGMENT_64` without write in its
/// initial protection on macOS).
const Load = struct { addr: usize, len: usize, offset: u64 };
const max_loads = 8;
const Phdr = extern struct { type: u32, flags: u32, offset: u64, vaddr: u64, paddr: u64, filesz: u64, memsz: u64, @"align": u64 };
var exe_file_var: ExeFile = .{};
const exe_file = split.cell(&exe_file_var, "alloc.exe_file");

/// Whether `mapRun` maps runs on this target: Linux and macOS.
pub const maps_files = builtin.os.tag == .linux or builtin.os.tag == .macos;

/// The pages of the executable's file that hold `bytes`, a run of a
/// read-only part of the running image (an `$embed`, a literal), mapped
/// privately (`MAP_PRIVATE`), so the kernel reads each page from the file
/// as it is first touched, shares it with the page cache, and copies it
/// for this mapping alone when it is first written: a List over them
/// owns its elements as any List does, and no other value sees its
/// writes. Its address within a page is the run's, so it keeps the run's
/// alignment. Null, and the caller copies, off Linux and macOS, where the
/// file cannot be opened (`/proc/self/exe`, `_NSGetExecutablePath`) or is
/// not the image (a universal binary's file begins with its own header,
/// and a build put at the macOS path since has its own load commands),
/// for a run not in a read-only loaded part, when `map_spans_max` runs are
/// mapped, or when the system refuses. The mapping is given back by
/// `free` or by growing the List past it, which copies (`releaseMapped`,
/// `remap`).
pub fn mapRun(bytes: []const u8) ?[*]u8 {
    if (!maps_files or bytes.len < map_min) return null;
    mapped_lock.lock();
    defer mapped_lock.unlock();
    const exe = exe_file;
    if (exe.fd == -2) openExe(exe);
    if (exe.fd < 0 or mapped_count.load(.monotonic) == map_spans_max) return null;
    const at = @intFromPtr(bytes.ptr);
    for (exe.loads[0..exe.load_count]) |l| {
        if (at < l.addr or at + bytes.len > l.addr + l.len) continue;
        const off = at - l.addr + l.offset;
        const page = std.heap.pageSize();
        const start = off - off % page;
        const len = off - start + bytes.len;
        const m = std.posix.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE }, exe.fd, @intCast(start)) catch return null;
        const n = mapped_count.load(.monotonic);
        mapped_spans[n] = .{ .start = @intFromPtr(m.ptr), .len = len };
        mapped_count.store(n + 1, .release);
        return m.ptr + (off - start);
    }
    return null;
}

/// Open the executable's file and find the read-only parts of the
/// running image it holds, once (`mapRun`, under its lock).
fn openExe(exe: *ExeFile) void {
    exe.fd = -1;
    exe.load_count = 0;
    if (builtin.os.tag == .linux) {
        const linux = std.os.linux;
        const ph: usize = linux.getauxval(std.elf.AT.PHDR);
        const num: usize = linux.getauxval(std.elf.AT.PHNUM);
        if (ph == 0 or num == 0) return;
        const phdrs = @as([*]const Phdr, @ptrFromInt(ph))[0..num];
        // How far the image is loaded from the addresses the headers
        // give (`PT_PHDR`).
        var bias: usize = 0;
        for (phdrs) |p| if (p.type == 6) {
            bias = ph -% p.vaddr;
        };
        for (phdrs) |p| {
            // PT_LOAD, without PF_W: what the file holds is what the image does.
            if (p.type != 1 or p.flags & 2 != 0) continue;
            if (exe.load_count == max_loads) break;
            exe.loads[exe.load_count] = .{ .addr = @intCast(p.vaddr +% bias), .len = @intCast(p.filesz), .offset = p.offset };
            exe.load_count += 1;
        }
        const rc = linux.open("/proc/self/exe", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (linux.errno(rc) != .SUCCESS) return;
        exe.fd = @intCast(rc);
    } else if (builtin.os.tag == .macos) {
        const macho = std.macho;
        const hdr: *const macho.mach_header_64 = @ptrCast(@alignCast(std.c._dyld_get_image_header(0) orelse return));
        if (hdr.magic != macho.MH_MAGIC_64) return;
        const slide = std.c._dyld_get_image_vmaddr_slide(0);
        var cmd: [*]const u8 = @ptrCast(hdr);
        cmd += @sizeOf(macho.mach_header_64);
        var has_uuid = false;
        for (0..hdr.ncmds) |_| {
            const lc: *align(1) const macho.load_command = @ptrCast(cmd);
            if (lc.cmd == .UUID) has_uuid = true;
            if (lc.cmd == .SEGMENT_64) {
                const seg: *align(1) const macho.segment_command_64 = @ptrCast(cmd);
                // Not written as the image loads: what the file holds is
                // what the image does.
                if (!seg.initprot.WRITE and seg.filesize > 0 and exe.load_count < max_loads) {
                    exe.loads[exe.load_count] = .{ .addr = @intCast(seg.vmaddr +% slide), .len = @intCast(seg.filesize), .offset = seg.fileoff };
                    exe.load_count += 1;
                }
            }
            cmd += lc.cmdsize;
        }
        var path: [4096]u8 = undefined;
        var size: u32 = path.len - 1;
        if (std.c._NSGetExecutablePath(&path, &size) != 0) return;
        const fd = std.c.open(@ptrCast(&path), .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
        if (fd < 0) return;
        // The path names a file, not the image, unlike Linux's
        // `/proc/self/exe`: it is the image only if it begins with the
        // image's own header and load commands, the image's LC_UUID among
        // them, which the linker derives from what it wrote. A universal
        // binary begins with its list of slices, and a build put at the
        // path since the image was loaded (installed by rename) has
        // another UUID. An image with no LC_UUID maps nothing.
        const commands = @as([*]const u8, @ptrCast(hdr))[0 .. @sizeOf(macho.mach_header_64) + hdr.sizeofcmds];
        if (!has_uuid or !beginsWith(fd, commands)) {
            _ = std.c.close(fd);
            return;
        }
        exe.fd = fd;
    }
}

/// Whether the file `fd` begins with the bytes `want`.
fn beginsWith(fd: i32, want: []const u8) bool {
    var buf: [512]u8 = undefined;
    var at: usize = 0;
    while (at < want.len) {
        const n = @min(buf.len, want.len - at);
        if (std.c.pread(fd, &buf, n, @intCast(at)) != @as(isize, @intCast(n))) return false;
        if (!std.mem.eql(u8, buf[0..n], want[at..][0..n])) return false;
        at += n;
    }
    return true;
}

/// Whether `p` lies in a run `mapRun` mapped. Out of line, as `freeSlow`
/// is, so no caller of the allocator that inlines it changes.
noinline fn isMapped(p: [*]const u8) bool {
    if (mapped_count.load(.acquire) == 0) return false;
    mapped_lock.lock();
    defer mapped_lock.unlock();
    const x = @intFromPtr(p);
    for (mapped_spans[0..mapped_count.load(.monotonic)]) |r| if (x >= r.start and x < r.start + r.len) return true;
    return false;
}

/// Give back the mapping of the run `memory` begins in, when it is one
/// (`mapRun`): true when it was.
fn releaseMapped(memory: []u8) bool {
    if (mapped_count.load(.acquire) == 0) return false;
    mapped_lock.lock();
    defer mapped_lock.unlock();
    const x = @intFromPtr(memory.ptr);
    const n = mapped_count.load(.monotonic);
    for (mapped_spans[0..n], 0..) |r, i| {
        if (x < r.start or x >= r.start + r.len) continue;
        unmapLarge(r.start, r.len);
        mapped_spans[i] = mapped_spans[n - 1];
        mapped_count.store(n - 1, .release);
        return true;
    }
    return false;
}

/// What `movePages` leaves where the pages were: nothing (`unmap`), or
/// fresh pages that read as zeros and are not resident (`refresh`), as a
/// span segment's units must stay mapped.
const Left = enum { unmap, refresh };

/// macOS: move the `len` bytes of whole pages at `from` to `to`, the
/// start of a fresh mapping at least that long, without copying them, as
/// Linux's `mremap` moves a mapping: `to` takes the pages `from` maps
/// (`mach_vm_remap`, sharing them), and `from` then leaves them, so
/// `to` holds them alone. A List grown past 16 MiB copied its old
/// elements into pages that each faulted in, where the system's own
/// allocator grows in place; at 10 workers that was 6% of fork.rig's
/// qsort (docs/history/records/2026-11/list-grow/). False, with nothing
/// moved, where the system refuses or elsewhere.
fn movePages(from: usize, to: usize, len: usize, left: Left) bool {
    if (builtin.os.tag != .macos) return false;
    if (builtin.is_test) calls_for_test.moves += 1;
    var target: u64 = to;
    var cur: c_int = 0;
    var max: c_int = 0;
    const task = std.c.mach_task_self();
    const vm_flags_fixed_overwrite: c_int = 0x4000;
    if (mach_vm_remap(task, &target, len, 0, vm_flags_fixed_overwrite, task, from, 0, &cur, &max, 1) != 0) return false;
    switch (left) {
        .unmap => unmapLarge(from, len),
        .refresh => _ = std.posix.mmap(@ptrFromInt(from), len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .FIXED = true }, -1, 0) catch {
            // The pages stay shared: copy them into `to` in its own
            // fresh pages, so neither range holds the other's.
            @branchHint(.cold);
            _ = std.posix.mmap(@ptrFromInt(to), len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .FIXED = true }, -1, 0) catch @panic("rig: a large block could not be moved");
            return false;
        },
    }
    return true;
}

/// `mach_vm_remap` (mach/mach_vm.h): maps at `target_address` the
/// `size` bytes `src_task` maps at `src_address`, shared when `copy` is
/// false.
extern "c" fn mach_vm_remap(target_task: std.c.mach_port_t, target_address: *u64, size: u64, mask: u64, flags: c_int, src_task: std.c.mach_port_t, src_address: u64, copy: c_int, cur_protection: *c_int, max_protection: *c_int, inheritance: c_uint) c_int;

/// A large block grown to `new_len`. A span grows where it lies or is
/// copied (below), or, past 16 MiB on macOS, moves its whole pages into
/// a fresh mapping when it starts on a page. A mapping of its own is
/// copied into a kept block that fits, which then keeps the old one in
/// turn, since a kept block's pages are resident and copying into them
/// costs less than faulting in fresh ones; else, from `move_large`, it
/// grows by moving its pages (`mremap` on Linux, `movePages` on macOS). A large block that
/// shrinks and stays large shrinks where it lies (`shrinkLarge`).
/// Anything else is left to the caller, which copies it into a new block.
fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret: usize) ?[*]u8 {
    // A mapped run is not this heap's: the caller copies it into a new
    // block and frees it (`mapRun`).
    if (memory.len >= map_min and isMapped(memory.ptr)) return null;
    if (resize(ctx, memory, alignment, new_len, ret)) return memory.ptr;
    if (classOf(memory.len, alignment) != null or classOf(new_len, alignment) != null) return null;
    const h = heap() orelse return null;
    if (new_len < memory.len) return shrinkLarge(h, memory, new_len);
    const old_size = largeSize(memory.len);
    const new_size = largeSize(new_len);
    if (isSpan(@intFromPtr(memory.ptr))) {
        // A span grows where it lies into a free span whose pages are
        // resident; else it is copied into such a span of its heap's,
        // which costs less than faulting in new pages; else it grows
        // where it lies into pages that fault in; else it is copied
        // into a new block.
        const at = @intFromPtr(memory.ptr);
        var fresh = false;
        const p: [*]u8 = blk: {
            if (new_size < span_max) {
                if (growSpan(h, at, old_size, new_size, false)) break :blk memory.ptr;
                if (takeSpan(h, false, spanUnits(new_size))) |q| break :blk @ptrFromInt(q);
                if (growSpan(h, at, old_size, new_size, true)) break :blk memory.ptr;
            }
            break :blk allocLargeFrom(h, new_len, alignment.toByteUnits(), &fresh) orelse return null;
        };
        if (p != memory.ptr) {
            // Into a fresh mapping of its own on macOS, the span's whole
            // pages move rather than copy (`movePages`), when it starts on
            // a page. A span it grew into, though fresh, is never one.
            const into_mapping = fresh and !isSpan(@intFromPtr(p)) and at % std.heap.pageSize() == 0;
            const whole = if (into_mapping) std.mem.alignBackward(usize, memory.len, std.heap.pageSize()) else 0;
            const moved = whole >= move_large and movePages(at, @intFromPtr(p), whole, .refresh);
            const from: usize = if (moved) whole else 0;
            @memcpy(p[from..memory.len], memory[from..]);
            freeSpan(h, at, old_size);
        }
        if (counts) h.count(@intCast(new_size - old_size), 0);
        return p;
    }
    // A mapping of its own, in whole system pages.
    const old_pages = mappedSize(memory.len);
    const new_pages = mappedSize(new_len);
    if (takeKept(&h.kept, new_pages)) |p| {
        handedOut(h, new_pages);
        @memcpy(p[0..memory.len], memory);
        freeLarge(h, memory.ptr, memory.len);
        if (counts) h.count(@intCast(new_size - old_size), 0);
        return p;
    }
    if (memory.len < move_large) return null;
    if (builtin.os.tag == .macos) {
        // macOS has no `mremap`: the block's pages move into a fresh
        // mapping (`movePages`), where the room past them faults in as
        // it is written.
        const to = mapLarge(new_pages) orelse return null;
        if (!movePages(@intFromPtr(memory.ptr), to, old_pages, .unmap)) {
            unmapLarge(to, new_pages);
            return null;
        }
        h.took(new_pages - old_pages);
        handedOut(h, new_pages - old_pages);
        trimKept(h);
        if (counts) h.count(@intCast(new_size - old_size), 0);
        return @ptrFromInt(to);
    }
    if (builtin.os.tag != .linux) return null;
    const linux = std.os.linux;
    // A block grown to `huge_large` moves to pages aligned for huge ones.
    const to = if (new_pages >= huge_large) mapLarge(new_pages) orelse return null else 0;
    if (builtin.is_test) calls_for_test.mremap += 1;
    const rc = linux.mremap(@alignCast(memory.ptr), old_pages, new_pages, .{ .MAYMOVE = true, .FIXED = to != 0 }, if (to != 0) @ptrFromInt(to) else null);
    if (@as(isize, @bitCast(rc)) < 0 and @as(isize, @bitCast(rc)) > -4096) {
        if (to != 0) unmapLarge(to, new_pages);
        return null;
    }
    // A block that grows to `huge_page` or more asks for huge pages, as
    // one taken afresh does. The range keeps the advice of the block it
    // grew from, so a block that had asked asks again only as it moves
    // to pages aligned for huge ones, as the system may have had no free
    // 2 MiB blocks for it when it asked.
    if (new_pages >= huge_page and (to != 0 or old_pages < huge_page)) _ = ask(rc, new_pages, .huge);
    // The pages moved stay; of the new ones, those a List is likely to
    // fill are faulted in at once.
    h.took(new_pages - old_pages);
    handedOut(h, new_pages - old_pages);
    trimKept(h);
    prefault(h, rc + old_pages, likelyFilled((new_pages - old_pages) / 2));
    if (counts) h.count(@intCast(new_size - old_size), 0);
    return @ptrFromInt(rc);
}

/// The large block `memory` cut to `new_len` bytes, still large, where
/// it lies, with no copy: a List or String fitted to its length
/// (`List.fit`). A span gives its units past the new length back to its
/// heap as a free span, as `freeSpan` gives back a span freed, joined
/// with the free span after it; a mapping of its own gives the system
/// pages past the new length back to the system (`munmap`). On any
/// thread, as a free is.
fn shrinkLarge(h: *Heap, memory: []u8, new_len: usize) [*]u8 {
    const at = @intFromPtr(memory.ptr);
    const old_size = largeSize(memory.len);
    const new_size = largeSize(new_len);
    if (isSpan(at)) {
        const seg = spanSegmentOf(at);
        const sp = &seg.heap.spans;
        const s = spanIndex(seg, at);
        const n = spanUnits(old_size);
        const keep = spanUnits(new_size);
        if (keep < n) {
            // Cut in two, both handed out, then the tail freed: it reads
            // as handed out until `freeSpan` takes the lock again, so no
            // thread takes it meanwhile.
            sp.lock.lock();
            if (check_owner and seg.tags[s] != n) {
                sp.lock.unlock();
                spanLost();
            }
            handOutSpan(seg, s, keep);
            handOutSpan(seg, s + keep, n - keep);
            sp.lock.unlock();
            freeSpan(h, spanAt(seg, s + keep), (n - keep) * span_unit);
        }
    } else {
        const old_pages = mappedSize(memory.len);
        const new_pages = mappedSize(new_len);
        if (new_pages < old_pages) {
            const tail = old_pages - new_pages;
            unmapLarge(at + new_pages, tail);
            // As `freeLarge` counts a block freed: what stays handed
            // out is the settled peak's measure.
            h.large_live -|= tail;
            h.large_peak = @max(h.large_peak, h.large_live);
        }
    }
    if (counts) h.count(-@as(isize, @intCast(old_size - new_size)), 0);
    return memory.ptr;
}

/// What `free`'s fast path leaves: a block of another thread's heap, a
/// larger or more aligned one, or a thread with no heap yet.
noinline fn freeSlow(memory: []u8, alignment: std.mem.Alignment) void {
    if (memory.len >= map_min and releaseMapped(memory)) return;
    const h = heap() orelse return;
    if (classOf(memory.len, alignment)) |c| {
        if (counts) h.count(-@as(isize, @intCast(classSize(c))), 0);
        return h.freeSmall(memory.ptr, c);
    }
    if (counts) h.count(-@as(isize, @intCast(largeSize(memory.len))), 0);
    freeLarge(h, memory.ptr, memory.len);
}

test "size classes cover every small size, each a fit for what it holds" {
    var len: usize = 1;
    while (len <= max_small) : (len += 1) {
        const c = classOf(len, .@"8").?;
        try std.testing.expect(classSize(c) >= len);
        if (c > 0) try std.testing.expect(classSize(c - 1) < @max(len, 8));
        // At most a ninth wasted past 64 bytes, and a fifth past 8 KiB.
        if (len > 64 and len <= eighths_max) try std.testing.expect(classSize(c) * 8 <= len * 9 + 8 * 8);
        if (len > eighths_max) try std.testing.expect(classSize(c) * 4 <= len * 5 + 4 * 8);
    }
    try std.testing.expect(classOf(max_small + 1, .@"8") == null);
    // An alignment the class does not keep moves to one that does.
    const c16 = classOf(24, .@"16").?;
    try std.testing.expect(classSize(c16) % 16 == 0 and classSize(c16) >= 24);
}

test "blocks are reused, large ones kept, and a block freed on another thread goes back to its heap" {
    const a = allocator;
    var ptrs: [1000][]u8 = undefined;
    for (&ptrs, 0..) |*p, i| {
        p.* = try a.alloc(u8, 1 + i * 37 % 5000);
        @memset(p.*, @truncate(i));
    }
    for (ptrs, 0..) |p, i| for (p) |b| try std.testing.expectEqual(@as(u8, @truncate(i)), b);
    for (ptrs) |p| a.free(p);
    const again = try a.alloc(u8, 100);
    a.free(again);
    const big = try a.alloc(u8, 1 << 20);
    const big_ptr = big.ptr;
    a.free(big);
    const big2 = try a.alloc(u8, 1 << 20);
    try std.testing.expectEqual(big_ptr, big2.ptr);
    a.free(big2);
    // Freed on another thread, taken back by this one.
    const x = try a.alloc(u8, 48);
    const T = struct {
        fn run(p: []u8) void {
            allocator.free(p);
            threadExit();
        }
    };
    const th = try std.Thread.spawn(.{}, T.run, .{x});
    th.join();
    // The free list of the class runs out first only after its own
    // blocks; drain it until the remote one comes back.
    var got = false;
    var held: [4096][]u8 = undefined;
    var n: usize = 0;
    while (n < held.len) : (n += 1) {
        held[n] = try a.alloc(u8, 48);
        if (held[n].ptr == x.ptr) {
            got = true;
            n += 1;
            break;
        }
    }
    for (held[0..n]) |p| a.free(p);
    try std.testing.expect(got);
}

test "a heap's frees of another heap's small blocks go onto its remote list a batch at a time" {
    var h = testHeap();
    var a = testHeap();
    var b = testHeap();
    const c = classOf(48, .@"8").?;
    var blocks: [out_batch + 1][*]u8 = undefined;
    for (&blocks) |*p| p.* = a.alloc(c).?;
    // A batch but one waits; the last sends the batch.
    for (blocks[0 .. out_batch - 1]) |p| h.freeSmall(p, c);
    try std.testing.expectEqual(@as(usize, 0), remoteLen(&a, c));
    h.freeSmall(blocks[out_batch - 1], c);
    try std.testing.expectEqual(@as(usize, out_batch), remoteLen(&a, c));
    // One more waits until a block of another heap takes its slot.
    h.freeSmall(blocks[out_batch], c);
    try std.testing.expectEqual(@as(usize, out_batch), remoteLen(&a, c));
    h.freeSmall(b.alloc(c).?, c);
    try std.testing.expectEqual(@as(usize, out_batch + 1), remoteLen(&a, c));
}

/// How many blocks `h`'s remote list of class `c` holds.
fn remoteLen(h: *Heap, c: usize) usize {
    var n: usize = 0;
    var b = h.remote[c].load(.acquire);
    while (b) |x| : (b = x.next) n += 1;
    return n;
}

test "four threads take, write, and free small blocks, most of them one another's, and no block is handed out twice" {
    const Shared = struct {
        // Blocks one thread made for another to check and free: an
        // address and a length, taken with a swap.
        slots: [256]std.atomic.Value(usize) = @splat(.init(0)),
        lens: [256]std.atomic.Value(usize) = @splat(.init(0)),
        bad: std.atomic.Value(usize) = .init(0),

        // Every byte of a block holds its own tag, so a block handed out
        // twice at once, written by both, fails the check of one.
        fn tag(b: []u8) u8 {
            return @truncate((@intFromPtr(b.ptr) >> 3) ^ b.len);
        }

        fn check(sh: *@This(), b: []u8) void {
            const want = tag(b);
            for (b) |x| if (x != want) {
                _ = sh.bad.fetchAdd(1, .monotonic);
                return;
            };
        }

        // Thread `t` puts its blocks in its quarter of the slots and takes
        // from the next thread's, so its batches fill with one heap's
        // blocks, and one time in eight from any thread's.
        fn run(sh: *@This(), t: usize) void {
            var rng = std.Random.DefaultPrng.init(t);
            const r = rng.random();
            const a = allocator;
            // Some blocks this thread keeps a while, freed by itself.
            var own: [32]?[]u8 = @splat(null);
            const q = sh.slots.len / 4;
            for (0..60_000) |_| {
                const from = if (r.uintLessThan(u8, 8) == 0) r.uintLessThan(usize, 4) else (t + 1) % 4;
                const i = from * q + r.uintLessThan(usize, q);
                const len = sh.lens[i].swap(0, .acquire);
                const at = if (len != 0) sh.slots[i].swap(0, .acquire) else 0;
                if (at != 0) {
                    const b = @as([*]u8, @ptrFromInt(at))[0..len];
                    sh.check(b);
                    a.free(b);
                }
                const size = 8 + r.uintLessThan(usize, if (r.uintLessThan(u8, 8) == 0) 4096 else 512);
                const b = a.alloc(u8, size) catch unreachable;
                @memset(b, tag(b));
                const k = r.uintLessThan(usize, own.len);
                const to = t * q + r.uintLessThan(usize, q);
                if (r.boolean()) {
                    if (own[k]) |o| {
                        sh.check(o);
                        a.free(o);
                    }
                    own[k] = b;
                } else if (sh.slots[to].cmpxchgStrong(0, @intFromPtr(b.ptr), .release, .monotonic) == null) {
                    sh.lens[to].store(b.len, .release);
                } else {
                    sh.check(b);
                    a.free(b);
                }
            }
            for (own) |o| if (o) |b| {
                sh.check(b);
                a.free(b);
            };
            threadExit();
        }
    };
    const sh = try std.testing.allocator.create(Shared);
    defer std.testing.allocator.destroy(sh);
    sh.* = .{};
    var threads: [4]std.Thread = undefined;
    for (&threads, 0..) |*t, k| t.* = try std.Thread.spawn(.{}, Shared.run, .{ sh, k });
    for (threads) |t| t.join();
    try std.testing.expectEqual(@as(usize, 0), sh.bad.load(.monotonic));
    for (&sh.slots, &sh.lens) |*slot, *len| if (len.load(.monotonic) != 0) {
        const b = @as([*]u8, @ptrFromInt(slot.load(.monotonic)))[0..len.load(.monotonic)];
        sh.check(b);
        allocator.free(b);
    };
    try std.testing.expectEqual(@as(usize, 0), sh.bad.load(.monotonic));
}

test "the heap that does the work faults in ahead, beside a thread that takes little, and two busy heaps fault lazily" {
    const a = allocator;
    // This thread's heap does the program's work: four times what every
    // heap has taken so far, and more.
    const work = try a.alloc(u8, 4 * taken_all.load(.monotonic) + (16 << 20));
    defer a.free(work);
    const me = heapForTest();
    try std.testing.expect(leads(me));
    // A thread that reads a file, as the blocking pool does: its buffer
    // makes a heap, which does not lead, and the first still does.
    const Reader = struct {
        fn run(buf: *[]u8, led: *bool) void {
            buf.* = allocator.alloc(u8, 1 << 20) catch unreachable;
            led.* = leads(heapForTest());
            threadExit();
        }
    };
    var buf: []u8 = undefined;
    var led = true;
    (try std.Thread.spawn(.{}, Reader.run, .{ &buf, &led })).join();
    a.free(buf);
    try std.testing.expect(!led);
    try std.testing.expect(leads(me));
    // A second thread that takes as much as the first: neither leads.
    const Worker = struct {
        fn run(n: usize, led_w: *bool, led_first: *bool, first: *const Heap) void {
            const got = allocator.alloc(u8, n) catch unreachable;
            led_w.* = leads(heapForTest());
            led_first.* = leads(first);
            allocator.free(got);
            threadExit();
        }
    };
    var led_first = true;
    (try std.Thread.spawn(.{}, Worker.run, .{ me.taken, &led, &led_first, me })).join();
    try std.testing.expect(!led);
    try std.testing.expect(!led_first);
    try std.testing.expect(!leads(me));
}

test "a zeroed block reads zero whether carved afresh, reused from a free list, or reused large" {
    const a = allocator;
    // A small block written and freed comes back zeroed.
    const x = try a.alloc(u8, 48);
    @memset(x, 0x5a);
    a.free(x);
    const y = allocZeroed(48, .@"1").?;
    for (y[0..48]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    a.free(y[0..48]);
    // A class never used before: carved afresh, zero untouched.
    const z = allocZeroed(24 << 10, .@"8").?;
    for (z[0 .. 24 << 10]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    a.free(z[0 .. 24 << 10]);
    // A large block written and freed is kept, and comes back zeroed.
    const big = try a.alloc(u8, 1 << 20);
    @memset(big, 0x5a);
    a.free(big);
    const again = allocZeroed(1 << 20, .@"8").?;
    for (again[0 .. 1 << 20]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    a.free(again[0 .. 1 << 20]);
}

test "on Linux a class's first page faults in only its first block, and its next pages whole" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    // A heap of its own, with a segment of its own, that faults in ahead,
    // as one that has done much work does, on a host whose memory is too
    // fragmented for huge pages, as a busy one's often is: on a huge page
    // the first write commits 2 MiB whatever is faulted in ahead.
    useBuddyinfoForTest(buddyinfo_fragmented);
    defer useBuddyinfoForTest(null);
    var h = testHeap();
    h.taken = prefault_big;
    const pg = std.heap.pageSize();
    // One block in each of twenty classes, as a small program's first
    // allocations are: most of their pages are never written.
    var first: usize = 0;
    for (0..20) |c| {
        const p = h.alloc(c) orelse return error.OutOfMemory;
        if (c == 0) first = @intFromPtr(p);
    }
    const seg = first & ~(segment_size - 1);
    try std.testing.expect(!try advisedHugeForTest(seg));
    // The header's page and a page or two a class, not a stretch of 1 MiB.
    const resident = try residentForTest(@ptrFromInt(seg), segment_size);
    if (resident > 48 * pg) std.debug.print("resident {d} bytes of the segment\n", .{resident});
    try std.testing.expect(resident <= 48 * pg);
    // A class past its first page faults in the next ones whole.
    const c = 25;
    const per = page_size / classSize(c);
    var last: usize = 0;
    for (0..2 * per + 1) |_| last = @intFromPtr(h.alloc(c) orelse return error.OutOfMemory);
    try std.testing.expectEqual(page_size, try residentForTest(@ptrFromInt(last & ~(page_size - 1)), page_size));
}

test "on Linux a segment that asks for huge pages is never faulted in ahead, and one of small pages is, a page at a time" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    defer useBuddyinfoForTest(null);
    // Forty pages of one class, in a segment of each kind: a class past
    // `starter_max`, whose first page is its own.
    const c = classOf(5 << 10, .@"8").?;
    const blocks = 40 * (page_size / classSize(c));
    for ([_]bool{ true, false }) |plenty| {
        useBuddyinfoForTest(if (plenty) buddyinfo_plenty else buddyinfo_fragmented);
        var h = testHeap();
        h.taken = prefault_big;
        const before = prefaults_for_test;
        var first: usize = 0;
        for (0..blocks) |i| {
            const p = h.alloc(c) orelse return error.OutOfMemory;
            if (i == 0) first = @intFromPtr(p);
            p[0] = 1;
        }
        const calls = prefaults_for_test - before;
        try std.testing.expectEqual(plenty, try advisedHugeForTest(first));
        try std.testing.expectEqual(plenty, segmentOf(@ptrFromInt(first)).huge);
        // With small pages: the header's page, and each of the forty.
        try std.testing.expectEqual(@as(usize, if (plenty) 0 else 41), calls);
    }
}

test "on Linux, while the keeper keeps Tables, a heap's new segment asks for nothing and is kept, faults in each page as its class takes it, never a window ahead, and none the keeper faulted in; with no keeper it asks" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    keeps_segments_for_test = true;
    defer keeps_segments_for_test = false;
    defer endKeptSegmentsForTest();
    const c = classOf(5 << 10, .@"8").?;
    const per = page_size / classSize(c);
    for ([_]bool{ true, false }) |keeps| {
        keeping.store(keeps, .monotonic);
        defer keeping.store(false, .monotonic);
        var h = testHeap();
        h.taken = prefault_windows_from;
        const before = prefaults_for_test;
        var first: usize = 0;
        for (0..20 * per) |i| {
            const p = h.alloc(c) orelse return error.OutOfMemory;
            if (i == 0) first = @intFromPtr(p);
            p[0] = 1;
        }
        const s = segmentOf(@ptrFromInt(first));
        try std.testing.expectEqual(keeps, s.kept);
        try std.testing.expectEqual(!keeps, s.huge);
        try std.testing.expectEqual(!keeps, try advisedHugeForTest(first));
        try std.testing.expectEqual(keeps, segmentKeptForTest(@intFromPtr(s)));
        if (!keeps) continue;
        // A page each, as its class takes it.
        try std.testing.expectEqual(@as(usize, 20), prefaults_for_test - before);
        try std.testing.expect(try residentForTest(@ptrCast(s), segment_size) <= 22 * page_size);
        // Pages the keeper faulted in, the heap does not.
        s.populated = s.used + 10;
        const again = prefaults_for_test;
        for (0..5 * per) |_| _ = h.alloc(c) orelse return error.OutOfMemory;
        try std.testing.expectEqual(again, prefaults_for_test);
        endKeptSegmentsForTest();
    }
}

test "on Linux a heap that has taken 64 MiB faults in a segment of small pages 1 MiB at a time" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_fragmented);
    defer useBuddyinfoForTest(null);
    var h = testHeap();
    h.taken = prefault_windows_from;
    const before = prefaults_for_test;
    // A class past `starter_max`, whose first page is its own.
    const c = classOf(5 << 10, .@"8").?;
    const per = page_size / classSize(c);
    const first = @intFromPtr(h.alloc(c) orelse return error.OutOfMemory);
    const seg = first & ~(segment_size - 1);
    // The first block's page came with the header's and the rest of
    // their window, in one call, and nothing past it.
    try std.testing.expectEqual(@as(usize, 1), prefaults_for_test - before);
    try std.testing.expectEqual(prefault_window, try residentForTest(@ptrFromInt(seg), segment_size));
    // Every page of the segment: one call for each of its four windows.
    for (0..(pages_per_segment - 1) * per - 1) |_| _ = h.alloc(c) orelse return error.OutOfMemory;
    try std.testing.expectEqual(@as(usize, 4), prefaults_for_test - before);
    try std.testing.expectEqual(segment_size, try residentForTest(@ptrFromInt(seg), segment_size));
    // A segment begun before its heap had taken that much goes on in
    // windows from the page it has reached.
    var g = testHeap();
    g.taken = prefault_big;
    for (0..3 * per) |_| _ = g.alloc(c) orelse return error.OutOfMemory;
    g.taken = prefault_windows_from;
    const mark = prefaults_for_test;
    for (0..(pages_per_segment - 4) * per) |_| _ = g.alloc(c) orelse return error.OutOfMemory;
    try std.testing.expectEqual(@as(usize, 4), prefaults_for_test - mark);
}

test "heaps that have each taken more than a segment fault in ahead, though neither leads, and one of a segment that does not lead faults lazily" {
    const a = allocator;
    const me = heapForTest();
    const mine = try a.alloc(u8, prefault_big);
    defer a.free(mine);
    try std.testing.expect(me.taken >= prefault_big);
    // A second thread that takes as much: neither leads, both fault in ahead.
    const Checker = struct {
        fn run(n: usize, first: *const Heap, out: *[4]bool) void {
            const got = allocator.alloc(u8, n) catch unreachable;
            const h = heapForTest();
            out.* = .{ leads(h), faultsAhead(h), leads(first), faultsAhead(first) };
            allocator.free(got);
            threadExit();
        }
    };
    var out: [4]bool = undefined;
    (try std.Thread.spawn(.{}, Checker.run, .{ me.taken, me, &out })).join();
    try std.testing.expectEqual([4]bool{ false, true, false, true }, out);
    // A heap of one segment, beside them, neither leads nor faults in ahead.
    var small: Heap = .{ .taken = segment_size };
    try std.testing.expect(!leads(&small));
    try std.testing.expect(!faultsAhead(&small));
}

/// A heap of its own for a test, owned by the running thread.
fn testHeap() Heap {
    var h: Heap = .{};
    if (check_owner) h.owner = threadToken();
    return h;
}

test "a freed large block serves a smaller request and keeps the rest, and a table dropped and built again takes no new pages" {
    var h = testHeap();
    h.taken = prefault_big;
    const mib: usize = 1 << 20;
    // A 4 MiB block freed serves two of 2 MiB, head then rest.
    const big = allocLarge(&h, 4 * mib).?;
    freeLarge(&h, big, 4 * mib);
    const a = allocLarge(&h, 2 * mib).?;
    const b = allocLarge(&h, 2 * mib).?;
    try std.testing.expectEqual(big, a);
    try std.testing.expectEqual(@intFromPtr(big) + 2 * mib, @intFromPtr(b));
    // 64 blocks of 512 KiB, 32 MiB, more than `keep_large`: built a
    // second time, they take no new pages.
    var blocks: [64][*]u8 = undefined;
    for (&blocks) |*p| p.* = allocLarge(&h, 512 << 10).?;
    for (blocks) |p| freeLarge(&h, p, 512 << 10);
    const taken = h.taken;
    for (&blocks) |*p| p.* = allocLarge(&h, 512 << 10).?;
    try std.testing.expectEqual(taken, h.taken);
    for (blocks) |p| freeLarge(&h, p, 512 << 10);
    // What it keeps warm stays within the most it handed out, and
    // `keep_large`.
    try std.testing.expect(h.spans.warm.bytes + h.spans.live <= h.spans.peak + keep_large);
    // Taken again, and three of each four freed: 24 MiB of free spans
    // of 1.5 MiB. Twenty blocks of 1.75 MiB, which none of them fits,
    // take new pages, past the settled peak, and the pages of warm spans
    // past the bound go back to the system: no more than `keep_large`
    // stay warm.
    for (&blocks) |*p| p.* = allocLarge(&h, 512 << 10).?;
    for (blocks, 0..) |p, i| if (i % 4 != 0) freeLarge(&h, p, 512 << 10);
    try std.testing.expectEqual(24 * mib, h.spans.warm.bytes);
    var more: [20][*]u8 = undefined;
    for (&more) |*p| p.* = allocLarge(&h, 7 * mib / 4).?;
    try std.testing.expect(h.taken > taken + 30 * mib);
    try std.testing.expect(h.spans.warm.bytes <= spanBound(&h.spans));
    try std.testing.expect(h.spans.warm.bytes <= keep_large);
    for (more) |p| freeLarge(&h, p, 7 * mib / 4);
    for (blocks, 0..) |p, i| if (i % 4 == 0) freeLarge(&h, p, 512 << 10);
    freeLarge(&h, a, 2 * mib);
    freeLarge(&h, b, 2 * mib);
    // A block of `span_max` or more is a mapping of its own, kept
    // within its own bound.
    const huge = allocLarge(&h, 64 * mib).?;
    try std.testing.expect(!isSpan(@intFromPtr(huge)));
    freeLarge(&h, huge, 64 * mib);
    try std.testing.expect(heldLarge(&h) <= keepBound(&h));
    trimAllForTest(&h);
}

test "a block grown as a List grows it, to past `keep_large`, keeps no more than `keep_large` of the blocks it grew from" {
    var h = testHeap();
    const mib: usize = 1 << 20;
    // Each growth takes a block twice the size and frees the old one,
    // whose pages stay resident while the new one, mostly untouched, is
    // filled: the heap keeps no more of them than `keep_large`.
    var len: usize = mib;
    var p = allocLarge(&h, len).?;
    while (len < 64 * mib) : (len *= 2) {
        const q = allocLarge(&h, 2 * len).?;
        freeLarge(&h, p, len);
        p = q;
        try std.testing.expect(heldLarge(&h) <= keep_large);
        try std.testing.expect(h.spans.warm.bytes <= keep_large);
    }
    // Dropped, the last block is kept: it is what the heap held at its
    // settled peak.
    freeLarge(&h, p, len);
    try std.testing.expect(heldLarge(&h) + h.large_live <= h.large_peak + keep_large);
    try std.testing.expect(heldLarge(&h) > keep_large);
    trimAllForTest(&h);
}

test "tables grown past `keep_large` in all, dropped, and built again take no new pages" {
    var h = testHeap();
    // 48 tables, each grown from 128 KiB to 512 KiB, all held at once
    // (24 MiB), then dropped: built again the same way, they take their
    // pages from what the heap kept.
    var tables: [48][*]u8 = undefined;
    for (0..2) |round| {
        const taken = h.taken;
        for (&tables) |*t| {
            var len: usize = 128 << 10;
            t.* = allocLarge(&h, len).?;
            while (len < 512 << 10) : (len *= 2) {
                const q = allocLarge(&h, 2 * len).?;
                freeLarge(&h, t.*, len);
                t.* = q;
            }
        }
        if (round == 1) try std.testing.expectEqual(taken, h.taken);
        for (tables) |t| freeLarge(&h, t, 512 << 10);
    }
    trimAllForTest(&h);
}

test "a heap that does not fault in ahead keeps `keep_resident` bytes of the large blocks it frees resident and the rest by address, and a busy heap keeps them all resident" {
    // The thread's heap holds a segment, so a new heap beside it does not lead.
    const one = try allocator.alloc(u8, 64);
    defer allocator.free(one);
    var h = testHeap();
    try std.testing.expect(!faultsAhead(&h));
    // 32 blocks of 64 KiB, 2 MiB in all, written and freed.
    var blocks: [32][*]u8 = undefined;
    for (&blocks) |*p| {
        p.* = allocLarge(&h, 64 << 10).?;
        @memset(p.*[0 .. 64 << 10], 1);
    }
    const taken = h.taken;
    for (blocks) |p| freeLarge(&h, p, 64 << 10);
    try std.testing.expect(h.spans.warm.bytes <= keep_resident);
    try std.testing.expect(h.spans.warm.bytes > 0);
    try std.testing.expectEqual(@as(usize, 2 << 20), h.spans.warm.bytes + h.spans.cold.bytes);
    // Taken again, the cold blocks serve them: no new pages, and each
    // block can be written whole.
    for (&blocks) |*p| {
        p.* = allocLarge(&h, 64 << 10).?;
        @memset(p.*[0 .. 64 << 10], 2);
    }
    try std.testing.expectEqual(taken, h.taken);
    try std.testing.expectEqual(@as(usize, 0), h.spans.warm.bytes + h.spans.cold.bytes);
    for (blocks) |p| freeLarge(&h, p, 64 << 10);
    trimAllForTest(&h);
    // A heap that faults in ahead keeps every block resident.
    var busy = testHeap();
    busy.taken = prefault_big;
    for (&blocks) |*p| p.* = allocLarge(&busy, 64 << 10).?;
    for (blocks) |p| freeLarge(&busy, p, 64 << 10);
    try std.testing.expectEqual(@as(usize, 2 << 20), busy.spans.warm.bytes);
    try std.testing.expectEqual(@as(usize, 0), busy.spans.cold.bytes);
    trimAllForTest(&busy);
}

test "on Linux a new block of 16 MiB or more, and one grown to it, is aligned for huge pages and asks for them while 2 MiB blocks are free, and a smaller one lies in a span segment that asks" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    var h = testHeap();
    const mib: usize = 1 << 20;
    const big = allocLarge(&h, 16 * mib).?;
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(big) % huge_page);
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(big)));
    const small = allocLarge(&h, 8 * mib).?;
    try std.testing.expect(isSpan(@intFromPtr(small)));
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(small)));
    freeLarge(&h, big, 16 * mib);
    freeLarge(&h, small, 8 * mib);
    trimAllForTest(&h);
    // A span of 8 MiB grown to 32 MiB: copied into a mapping of its own.
    trimAllForTest(heap().?);
    const a = allocator;
    const m = try a.alloc(u8, 8 * mib);
    @memset(m, 7);
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(m.ptr)));
    const g = a.remap(m, 32 * mib).?;
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(g.ptr) % huge_page);
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(g.ptr)));
    try std.testing.expectEqual(@as(u8, 7), g[8 * mib - 1]);
    a.free(g);
}

test "a large block grows into a kept block that fits, which keeps the old one, and takes no new pages" {
    const a = allocator;
    const h = heap().?;
    trimAllForTest(h);
    const mib: usize = 1 << 20;
    const k = try a.alloc(u8, 4 * mib);
    const m = try a.alloc(u8, 2 * mib);
    @memset(m, 7);
    a.free(k);
    const taken = h.taken;
    const g = a.remap(m, 4 * mib).?;
    try std.testing.expectEqual(k.ptr, g.ptr);
    try std.testing.expectEqual(@as(u8, 7), g[0]);
    try std.testing.expectEqual(@as(u8, 7), g[2 * mib - 1]);
    try std.testing.expectEqual(taken, h.taken);
    // The block it grew from is kept for the next.
    const again = try a.alloc(u8, 2 * mib);
    try std.testing.expectEqual(m.ptr, again.ptr);
    a.free(again);
    a.free(g);
    trimAllForTest(h);
}

test "a span grows where it lies: into the free span after it, at its segment's end into pages never handed out, and else by a copy" {
    const a = allocator;
    const h = heap().?;
    trimAllForTest(h);
    const kib: usize = 1 << 10;
    // Three spans, the segment's first: the second freed, the first
    // grows into it and takes no new pages.
    const x = try a.alloc(u8, 64 * kib);
    const y = try a.alloc(u8, 128 * kib);
    const z = try a.alloc(u8, 64 * kib);
    @memset(x, 9);
    @memset(z, 5);
    a.free(y);
    var taken = h.taken;
    const x2 = a.remap(x, 128 * kib).?;
    try std.testing.expectEqual(x.ptr, x2.ptr);
    try std.testing.expectEqual(taken, h.taken);
    // What it left of the free span serves the next.
    const w = try a.alloc(u8, 64 * kib);
    try std.testing.expectEqual(@intFromPtr(x.ptr) + 128 * kib, @intFromPtr(w.ptr));
    // The last span grows at the segment's end: only the growth is new.
    taken = h.taken;
    const z2 = a.remap(z, 512 * kib).?;
    try std.testing.expectEqual(z.ptr, z2.ptr);
    try std.testing.expectEqual(taken + 448 * kib, h.taken);
    try std.testing.expectEqual(@as(u8, 5), z2[64 * kib - 1]);
    // A span with one handed out after it is copied, and stays free for
    // the next that fits.
    const x3 = a.remap(x2, 256 * kib).?;
    try std.testing.expect(x3.ptr != x2.ptr);
    try std.testing.expectEqual(@as(u8, 9), x3[0]);
    try std.testing.expectEqual(@as(u8, 9), x3[64 * kib - 1]);
    // A span grown to `span_max` is copied into a mapping of its own.
    @memset(x3, 3);
    const big = a.remap(x3, span_max).?;
    try std.testing.expect(!isSpan(@intFromPtr(big.ptr)));
    try std.testing.expectEqual(@as(u8, 3), big[256 * kib - 1]);
    a.free(big);
    a.free(w);
    a.free(z2);
    trimAllForTest(h);
}

test "a large block that shrinks keeps its place and its bytes: a span's units past it serve the next block, a mapping's pages go back to the system" {
    const a = allocator;
    const h = heap().?;
    trimAllForTest(h);
    const kib: usize = 1 << 10;
    // A span with one handed out after it: its tail is a free span the
    // next block takes, and the span grows into it again.
    const x = try a.alloc(u8, 256 * kib);
    const y = try a.alloc(u8, 64 * kib);
    @memset(x, 4);
    const taken = h.taken;
    const x2 = a.remap(x, 100 * kib).?;
    try std.testing.expectEqual(x.ptr, x2.ptr);
    try std.testing.expectEqual(@as(u8, 4), x2[100 * kib - 1]);
    const w = try a.alloc(u8, 128 * kib);
    try std.testing.expectEqual(@intFromPtr(x.ptr) + 100 * kib, @intFromPtr(w.ptr));
    a.free(w);
    const x3 = a.remap(x2, 200 * kib).?;
    try std.testing.expectEqual(x.ptr, x3.ptr);
    try std.testing.expectEqual(@as(u8, 4), x3[0]);
    try std.testing.expectEqual(taken, h.taken);
    // One shrunk to a small block's size is copied, as the caller does.
    try std.testing.expect(a.remap(x3, 16 * kib) == null);
    // A shrink within its units changes nothing.
    try std.testing.expectEqual(x.ptr, a.remap(x3, 200 * kib - 100).?.ptr);
    a.free(x3[0 .. 200 * kib - 100]);
    a.free(y);
    // A mapping of its own gives back its pages past the new length, and
    // is freed at that length.
    const mib: usize = 1 << 20;
    const m = try a.alloc(u8, 40 * mib);
    try std.testing.expect(!isSpan(@intFromPtr(m.ptr)));
    @memset(m[0 .. 3 * mib], 6);
    const unmaps = calls_for_test.munmap;
    const m2 = a.remap(m, 3 * mib).?;
    try std.testing.expectEqual(m.ptr, m2.ptr);
    try std.testing.expectEqual(unmaps + 1, calls_for_test.munmap);
    try std.testing.expectEqual(@as(u8, 6), m2[3 * mib - 1]);
    a.free(m2);
    trimAllForTest(h);
}

test "a span takes its units and no more, a block aligned to a page is aligned as asked, and one aligned past a page is refused" {
    var h = testHeap();
    h.taken = prefault_big;
    // Blocks of 34.5 KB, Trig's `ast.NodeRec`, lie 36 KiB apart.
    var b: [3][*]u8 = undefined;
    for (&b) |*p| p.* = allocLarge(&h, 34_500).?;
    try std.testing.expectEqual(@intFromPtr(b[0]) + (36 << 10), @intFromPtr(b[1]));
    try std.testing.expectEqual(@intFromPtr(b[1]) + (36 << 10), @intFromPtr(b[2]));
    try std.testing.expectEqual(3 * (36 << 10), h.spans.live);
    for (b) |p| freeLarge(&h, p, 34_500);
    try std.testing.expectEqual(@as(usize, 0), h.spans.live);
    // Aligned to a system page: on Linux, 4 KiB, a unit, so a span; on
    // the Mac, 16 KiB, past a unit, so a mapping, whose pages are whole.
    const pg = std.heap.pageSize();
    const al = allocLargeFrom(&h, 34_500, pg, null).?;
    try std.testing.expectEqual(pg <= span_unit, isSpan(@intFromPtr(al)));
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(al) % pg);
    freeLarge(&h, al, 34_500);
    trimAllForTest(&h);
    // Past a page, no block is handed out, on either system, as before
    // spans: every entry refuses it before `allocLargeFrom`.
    const past = std.mem.Alignment.fromByteUnits(2 * pg);
    try std.testing.expect(allocSlow(34_500, past) == null);
    try std.testing.expect(allocZeroed(34_500, past) == null);
}

test "a span's pages given back are those wholly inside it past the one that holds its start" {
    const pg = std.heap.pageSize();
    const base: usize = 1 << 30;
    try std.testing.expect(innerPages(base, pg) == null);
    const whole = innerPages(base, 4 * pg).?;
    try std.testing.expectEqual(base + pg, @intFromPtr(whole.at));
    try std.testing.expectEqual(3 * pg, whole.len);
    // A span that begins and ends inside pages keeps both.
    const part = innerPages(base + 4096, 3 * pg).?;
    try std.testing.expectEqual(base + (if (pg == 4096) 2 * pg else pg), @intFromPtr(part.at));
    try std.testing.expectEqual(2 * pg, part.len);
}

test "spans freed join the free spans beside them, in any order, and one freed on another thread goes back to its heap" {
    var h = testHeap();
    h.taken = prefault_big;
    const kib: usize = 1 << 10;
    var b: [4][*]u8 = undefined;
    for (&b) |*p| p.* = allocLarge(&h, 256 * kib).?;
    const taken = h.taken;
    // The first and the third, then the second between them, freed by a
    // thread with a heap of its own.
    freeLarge(&h, b[0], 256 * kib);
    freeLarge(&h, b[2], 256 * kib);
    const T = struct {
        fn run(p: [*]u8) void {
            freeLarge(heap().?, p, 256 << 10);
            threadExit();
        }
    };
    (try std.Thread.spawn(.{}, T.run, .{b[1]})).join();
    try std.testing.expectEqual(768 * kib, h.spans.warm.bytes);
    try std.testing.expectEqual(256 * kib, h.spans.live);
    // One span of all three serves a block of their length.
    const all = allocLarge(&h, 768 * kib).?;
    try std.testing.expectEqual(b[0], all);
    try std.testing.expectEqual(taken, h.taken);
    try std.testing.expectEqual(@as(usize, 0), h.spans.warm.bytes);
    freeLarge(&h, all, 768 * kib);
    freeLarge(&h, b[3], 256 * kib);
    try std.testing.expectEqual(@as(usize, 1 << 20), h.spans.warm.bytes);
    trimAllForTest(&h);
}

test "a heap with no free span that fits takes a warm one of another heap's, which stays that heap's" {
    const a = allocator;
    const h = heap().?;
    trimAllForTest(h);
    // A thread takes a span, writes it, and frees it: its heap keeps it
    // warm.
    const T = struct {
        fn run(at: *[*]u8) void {
            const p = allocator.alloc(u8, 1 << 20) catch unreachable;
            @memset(p, 1);
            at.* = p.ptr;
            allocator.free(p);
            threadExit();
        }
    };
    var theirs: [*]u8 = undefined;
    (try std.Thread.spawn(.{}, T.run, .{&theirs})).join();
    const owner = spanSegmentOf(@intFromPtr(theirs)).heap;
    try std.testing.expect(owner != h);
    const warm = owner.spans.warm.bytes;
    try std.testing.expect(warm >= 1 << 20);
    steals_for_test = true;
    defer steals_for_test = false;
    const taken = h.taken;
    const p = try a.alloc(u8, 1 << 20);
    try std.testing.expectEqual(taken, h.taken);
    const from = spanSegmentOf(@intFromPtr(p.ptr)).heap;
    try std.testing.expect(from != h);
    const handed_out = from.spans.live;
    // Freed, it is its own heap's again, zeroed for the next that asks.
    a.free(p);
    try std.testing.expectEqual(handed_out - (1 << 20), from.spans.live);
    const again = allocZeroed(1 << 20, .@"8").?;
    for (again[0 .. 1 << 20]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    a.free(again[0 .. 1 << 20]);
}

test "four threads take, write, grow, and free spans, many of them one another's, and every block holds what was written" {
    const Shared = struct {
        // Blocks one thread made for another to check, grow, or free:
        // an address and a length, taken with a swap.
        slots: [64]std.atomic.Value(usize) = @splat(.init(0)),
        lens: [64]std.atomic.Value(usize) = @splat(.init(0)),
        bad: std.atomic.Value(usize) = .init(0),

        fn check(sh: *@This(), b: []u8) void {
            const want: u8 = @truncate(@intFromPtr(b.ptr) >> 14);
            if (b[0] != want or b[b.len / 2] != want or b[b.len - 1] != want) _ = sh.bad.fetchAdd(1, .monotonic);
        }

        fn fill(b: []u8) void {
            const v: u8 = @truncate(@intFromPtr(b.ptr) >> 14);
            b[0] = v;
            b[b.len / 2] = v;
            b[b.len - 1] = v;
        }

        fn run(sh: *@This(), seed: u64) void {
            steals_for_test = true;
            var rng = std.Random.DefaultPrng.init(seed);
            const r = rng.random();
            const a = allocator;
            for (0..4000) |_| {
                const i = r.uintLessThan(usize, sh.slots.len);
                // The block in a slot, whoever made it: grown, or freed.
                const len = sh.lens[i].swap(0, .acquire);
                const at = if (len != 0) sh.slots[i].swap(0, .acquire) else 0;
                var mine: ?[]u8 = null;
                if (at != 0) {
                    const b = @as([*]u8, @ptrFromInt(at))[0..len];
                    sh.check(b);
                    if (r.boolean() and len < 4 << 20) {
                        const g = a.remap(b, len * 2) orelse blk: {
                            const q = a.alloc(u8, len * 2) catch unreachable;
                            @memcpy(q[0..len], b);
                            a.free(b);
                            break :blk q;
                        };
                        // What it held came with it.
                        const want: u8 = @truncate(at >> 14);
                        if (g[0] != want or g[len - 1] != want) _ = sh.bad.fetchAdd(1, .monotonic);
                        mine = g;
                    } else a.free(b);
                }
                const b = mine orelse a.alloc(u8, (40 << 10) + r.uintLessThan(usize, 1 << 20)) catch unreachable;
                fill(b);
                // Into a slot, if it is empty; else freed here.
                if (sh.slots[i].cmpxchgStrong(0, @intFromPtr(b.ptr), .release, .monotonic) == null) {
                    sh.lens[i].store(b.len, .release);
                } else {
                    sh.check(b);
                    a.free(b);
                }
            }
            threadExit();
        }
    };
    var sh: Shared = .{};
    var threads: [4]std.Thread = undefined;
    for (&threads, 0..) |*t, k| t.* = try std.Thread.spawn(.{}, Shared.run, .{ &sh, @as(u64, k + 1) });
    for (threads) |t| t.join();
    try std.testing.expectEqual(@as(usize, 0), sh.bad.load(.monotonic));
    for (&sh.slots, &sh.lens) |*slot, *len| if (len.load(.monotonic) != 0) {
        const b = @as([*]u8, @ptrFromInt(slot.load(.monotonic)))[0..len.load(.monotonic)];
        sh.check(b);
        allocator.free(b);
    };
    try std.testing.expectEqual(@as(usize, 0), sh.bad.load(.monotonic));
}

test "on Linux a span segment asks for huge pages for all of it while 2 MiB blocks are free for it and 8 more" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    defer useBuddyinfoForTest(null);
    // 17 free blocks: too few for a span segment's 16 and 8 more.
    for ([_]bool{ true, false }) |plenty| {
        useBuddyinfoForTest(if (plenty) buddyinfo_plenty else buddyinfo_low);
        var h = testHeap();
        const p = allocLarge(&h, 64 << 10).?;
        try std.testing.expect(isSpan(@intFromPtr(p)));
        const seg = @intFromPtr(spanSegmentOf(@intFromPtr(p)));
        try std.testing.expectEqual(plenty, try advisedHugeForTest(seg));
        try std.testing.expectEqual(plenty, try advisedHugeForTest(seg + span_segment_size - 1));
        freeLarge(&h, p, 64 << 10);
        trimAllForTest(&h);
    }
}

test "on Linux free spans apart, more than a batch holds, all give their pages back in batches and go back cold, and the spans between them keep theirs" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var h = testHeap();
    h.taken = prefault_big;
    const len: usize = 40 << 10;
    const pg = std.heap.pageSize();
    var spans: [2 * batch_max + 10][*]u8 = undefined;
    for (&spans) |*p| {
        p.* = allocLarge(&h, len).?;
        @memset(p.*[0..len], 3);
    }
    // Every other span freed: free spans with a span in use between.
    var freed: usize = 0;
    for (spans, 0..) |p, i| if (i % 2 == 0) {
        freeLarge(&h, p, len);
        freed += 1;
    };
    try std.testing.expect(freed > batch_max);
    try std.testing.expectEqual(freed * len, h.spans.warm.bytes);
    try std.testing.expectEqual(freed * (len - pg), coolSpans(&h, true, null));
    try std.testing.expectEqual(@as(usize, 0), h.spans.warm.bytes);
    try std.testing.expectEqual(freed * len, h.spans.cold.bytes);
    for (spans, 0..) |p, i| {
        try std.testing.expectEqual(if (i % 2 == 0) pg else len, try residentForTest(p, len));
        if (i % 2 == 1) try std.testing.expectEqual(@as(u8, 3), p[len - 1]);
    }
    for (spans, 0..) |p, i| if (i % 2 == 1) freeLarge(&h, p, len);
    trimAllForTest(&h);
}

test "on Linux a free span whose pages went back to the system holds one page, and is written whole when taken again" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var h = testHeap();
    h.taken = prefault_big;
    const p = allocLarge(&h, 1 << 20).?;
    @memset(p[0 .. 1 << 20], 7);
    freeLarge(&h, p, 1 << 20);
    try std.testing.expectEqual(@as(usize, 1 << 20), try residentForTest(p, 1 << 20));
    try std.testing.expectEqual((1 << 20) - std.heap.pageSize(), coolSpans(&h, true, null));
    try std.testing.expectEqual(std.heap.pageSize(), try residentForTest(p, 1 << 20));
    const q = allocLarge(&h, 1 << 20).?;
    try std.testing.expectEqual(p, q);
    @memset(q[0 .. 1 << 20], 8);
    freeLarge(&h, q, 1 << 20);
    trimAllForTest(&h);
}

test "on Linux a new segment is aligned for huge pages and asks for them while 2 MiB blocks are free, of a heap that faults in ahead or not" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    // The thread's heap takes two segments' worth, so a new heap of one
    // segment beside it does not lead.
    const mine = try allocator.alloc(u8, prefault_big);
    defer allocator.free(mine);
    var busy = testHeap();
    busy.taken = prefault_big;
    const p = busy.newPage(0).?;
    const s = p & ~(segment_size - 1);
    try std.testing.expectEqual(@as(usize, 0), s % huge_page);
    try std.testing.expect(try advisedHugeForTest(s));
    try std.testing.expect(try advisedHugeForTest(s + segment_size - 1));
    var small = testHeap();
    const q = small.newPage(0).?;
    try std.testing.expect(!faultsAhead(&small));
    try std.testing.expect(try advisedHugeForTest(q));
}

test "on Linux the first segment of a worker's heap started small keeps small pages for its first 2 MiB, and its next asks for huge pages whole" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    var h = testHeap();
    h.start_small = true;
    const p = h.newPage(0).?;
    const s = p & ~(segment_size - 1);
    try std.testing.expect(!segmentOf(@ptrFromInt(p)).huge);
    try std.testing.expect(!try advisedHugeForTest(s));
    try std.testing.expect(!try advisedHugeForTest(s + huge_page - 1));
    try std.testing.expect(try advisedHugeForTest(s + huge_page));
    try std.testing.expect(try advisedHugeForTest(s + segment_size - 1));
    // Its first block faults in a small page, not 2 MiB.
    @as(*u8, @ptrFromInt(p)).* = 1;
    try std.testing.expect(try residentForTest(@ptrFromInt(s), huge_page) < huge_page);
    // Its next segment asks for huge pages whole.
    segmentOf(@ptrFromInt(p)).used = pages_per_segment;
    const q = h.newPage(0).?;
    try std.testing.expect(q & ~(segment_size - 1) != s);
    try std.testing.expect(segmentOf(@ptrFromInt(q)).huge);
    try std.testing.expect(try advisedHugeForTest(q));
}

test "on macOS a block that grows past 16 MiB moves its pages rather than copying them, from a span that starts on a page or from a mapping, and keeps its bytes" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const a = allocator;
    const pg = std.heap.pageSize();
    // A span under 16 MiB, filled, grown past it into a mapping.
    var b = try a.alloc(u8, 15 << 20);
    for (b, 0..) |*x, i| x.* = @truncate(i *% 7);
    const aligned = @intFromPtr(b.ptr) % pg == 0;
    var before = calls_for_test.moves;
    b = a.remap(b, 30 << 20) orelse return error.TestUnexpectedResult;
    for (b[0 .. 15 << 20], 0..) |x, i| try std.testing.expectEqual(@as(u8, @truncate(i *% 7)), x);
    for (b[15 << 20 ..]) |x| try std.testing.expectEqual(@as(u8, 0), x);
    try std.testing.expectEqual(@as(usize, @intFromBool(aligned)), calls_for_test.moves - before);
    // The span it left, its pages mapped afresh, is taken and written.
    const c = try a.alloc(u8, 15 << 20);
    @memset(c, 9);
    a.free(c);
    // The mapping, grown again: its pages move, and its bytes stay.
    @memset(b[15 << 20 ..], 3);
    before = calls_for_test.moves;
    b = a.remap(b, 60 << 20) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 1), calls_for_test.moves - before);
    for (b[0 .. 15 << 20], 0..) |x, i| try std.testing.expectEqual(@as(u8, @truncate(i *% 7)), x);
    for (b[15 << 20 .. 30 << 20]) |x| try std.testing.expectEqual(@as(u8, 3), x);
    for (b[30 << 20 ..]) |x| try std.testing.expectEqual(@as(u8, 0), x);
    a.free(b);
}

test "Lists of large blocks under 16 MiB, taken, grown by doubling, and freed, three times over, make no mmap, munmap, or mremap" {
    const a = allocator;
    trimAllForTest(heap().?);
    const before = calls_for_test;
    var lists: [48][]u8 = undefined;
    for (0..3) |round| {
        // 48 Lists of 40 to 88 KiB, each grown five times to twice its
        // length, in turn, as a program that fills them together does;
        // a third of them stop a doubling early.
        for (&lists, 0..) |*l, i| {
            l.* = try a.alloc(u8, (40 + 8 * (i % 7)) << 10);
            @memset(l.*, @truncate(i + 1));
        }
        for (0..5) |step| for (&lists, 0..) |*l, i| {
            if (step == 4 and i % 3 == round) continue;
            const old = l.len;
            l.* = a.remap(l.*, 2 * old) orelse blk: {
                const q = try a.alloc(u8, 2 * old);
                @memcpy(q[0..old], l.*);
                a.free(l.*);
                break :blk q;
            };
            @memset(l.*[old..], @truncate(i + 1));
        };
        for (lists, 0..) |l, i| {
            try std.testing.expectEqual(@as(u8, @truncate(i + 1)), l[0]);
            try std.testing.expectEqual(@as(u8, @truncate(i + 1)), l[l.len - 1]);
        }
        // Every other one is freed, and a block 24 KiB shorter taken in
        // its place, which leaves a piece too small for any large block.
        for (&lists, 0..) |*l, i| if (i % 2 == 0) {
            const n = l.len - (24 << 10);
            a.free(l.*);
            l.* = try a.alloc(u8, n);
        };
        for (lists) |l| a.free(l);
    }
    const made = calls_for_test;
    try std.testing.expectEqual(before.mmap, made.mmap);
    try std.testing.expectEqual(before.munmap, made.munmap);
    try std.testing.expectEqual(before.mremap, made.mremap);
}

/// Readings of /proc/buddyinfo for the tests: memory with free 2 MiB
/// blocks to spare, and memory fragmented as a busy build host's is.
const buddyinfo_plenty =
    \\Node 0, zone      DMA      0      0      0      0      0      0      0      0      1      1      2
    \\Node 0, zone    DMA32    211    395    378    717    515    367    336    236    159      3      0
    \\Node 0, zone   Normal 364636 108634  62179  57000  38809  19951   4972   7065   2464    300      8
    \\
;
const buddyinfo_fragmented =
    \\Node 0, zone      DMA      0      0      0      0      0      0      0      0      1      1      2
    \\Node 0, zone    DMA32    211    395    378    717    515    367    336    236    159      1      0
    \\Node 0, zone   Normal 1359150  17930   6222   5728   3186   1669   1392   3119   2467     1      0
    \\
;

test "free 2 MiB blocks are counted from orders 9 and up, an order-10 block as two, outside the DMA zone" {
    try std.testing.expectEqual(@as(usize, 3 + 300 + 16), freeHugeBlocks(buddyinfo_plenty, null, true));
    try std.testing.expectEqual(@as(usize, 2), freeHugeBlocks(buddyinfo_fragmented, null, true));
    try std.testing.expectEqual(@as(usize, 0), freeHugeBlocks("", null, true));
}

/// Readings of /proc/buddyinfo for the tests: a quiet host's idle level
/// of free 2 MiB blocks, and memory partly fragmented.
const buddyinfo_idle =
    \\Node 0, zone      DMA      0      0      0      0      0      0      0      0      1      1      2
    \\Node 0, zone    DMA32    225    437    407    793    594    402    356    236    163      4      0
    \\Node 0, zone   Normal 220790 283987 134655  91745  51471  16101   6882   8684   1943     92      2
    \\
;
const buddyinfo_partly =
    \\Node 0, zone      DMA      0      0      0      0      0      0      0      0      1      1      2
    \\Node 0, zone    DMA32    225    437    407    793    594    402    356    236    163      4      0
    \\Node 0, zone   Normal 350327 293013 229278 138927  72867  28994   8972   3759   1173     51      0
    \\
;

test "on Linux a Table asks for huge pages with 100 free 2 MiB blocks, a quiet host's idle level, and not with 55, memory partly fragmented" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    try std.testing.expectEqual(@as(usize, 100), freeHugeBlocks(buddyinfo_idle, null, true));
    try std.testing.expectEqual(@as(usize, 55), freeHugeBlocks(buddyinfo_partly, null, true));
    defer useBuddyinfoForTest(null);
    useBuddyinfoForTest(buddyinfo_idle);
    try std.testing.expect(hugeFree());
    useBuddyinfoForTest(buddyinfo_partly);
    try std.testing.expect(!hugeFree());
}

/// A reading of /proc/buddyinfo for the tests: 17 free 2 MiB blocks, a
/// build host's level, where a Table's spare of 64 is not there.
const buddyinfo_low =
    \\Node 0, zone      DMA      0      0      0      0      0      0      0      0      1      1      2
    \\Node 0, zone    DMA32    644    647    573    798    522    427    347    248    119      1      0
    \\Node 0, zone   Normal 166456 136034  11485  85382  67040  16083   9468   1953    108     14      1
    \\
;

test "on Linux a new segment or large block asks for huge pages while free 2 MiB blocks number its own and 8 more, where a Table asks for none" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    try std.testing.expectEqual(@as(usize, 17), freeHugeBlocks(buddyinfo_low, null, true));
    useBuddyinfoForTest(buddyinfo_low);
    defer useBuddyinfoForTest(null);
    try std.testing.expect(!hugeFree());
    try std.testing.expect(hugeFreeFor(9));
    // Each test from here reads afresh, as nothing took the blocks it
    // asked for.
    useBuddyinfoForTest(buddyinfo_low);
    try std.testing.expect(!hugeFreeFor(10));
    // A segment needs 2 blocks, a block of 16 MiB 8: both leave 8 free.
    useBuddyinfoForTest(buddyinfo_low);
    const mine = try allocator.alloc(u8, prefault_big);
    defer allocator.free(mine);
    var busy = testHeap();
    busy.taken = prefault_big;
    const p = busy.newPage(0).?;
    try std.testing.expect(try advisedHugeForTest(p & ~(segment_size - 1)));
    useBuddyinfoForTest(buddyinfo_low);
    var h = testHeap();
    const mib: usize = 1 << 20;
    const big = allocLarge(&h, 16 * mib).?;
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(big)));
    // A span segment needs 16, and 8 more: the 9 left are too few.
    const span = allocLarge(&h, 8 * mib).?;
    try std.testing.expect(isSpan(@intFromPtr(span)));
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(span)));
    freeLarge(&h, big, 16 * mib);
    freeLarge(&h, span, 8 * mib);
    trimAllForTest(&h);
}

test "on Linux a burst of Tables reads /proc/buddyinfo once, and a reading older than a few milliseconds is read again" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    defer useBuddyinfoForTest(null);
    defer clock_for_test = null;
    // The clock's time kept in a reading wraps past 2^56 ns of uptime.
    for ([_]u64{ 1 << 40, (1 << 57) + (1 << 40) }) |start| {
        useBuddyinfoForTest(buddyinfo_idle);
        clock_for_test = start;
        const before = buddyinfo_reads;
        for (0..43) |_| try std.testing.expect(hugeFree());
        try std.testing.expectEqual(before + 1, buddyinfo_reads);
        // Memory fragments: the reading kept answers until its life is over.
        buddyinfo_for_test = buddyinfo_partly;
        clock_for_test.? += reading_life_ns - (1 << 17);
        try std.testing.expect(hugeFree());
        try std.testing.expectEqual(before + 1, buddyinfo_reads);
        clock_for_test.? += 1 << 17;
        try std.testing.expect(!hugeFree());
        try std.testing.expectEqual(before + 2, buddyinfo_reads);
    }
}

test "on Linux a kept reading may tell a new segment no, but a yes is read again and takes the segment's blocks from the reading kept" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_low);
    defer useBuddyinfoForTest(null);
    clock_for_test = 1 << 40;
    defer clock_for_test = null;
    const before = buddyinfo_reads;
    // 17 free: a Table's reading is kept, then too few for 10 blocks and
    // 8 more answers with no new reading.
    try std.testing.expect(!hugeFree());
    try std.testing.expect(!hugeFreeFor(10));
    try std.testing.expectEqual(before + 1, buddyinfo_reads);
    // Enough for 2 and 8 more: read again, and the 2 are taken from it.
    try std.testing.expect(hugeFreeFor(2));
    try std.testing.expectEqual(before + 2, buddyinfo_reads);
    try std.testing.expectEqual(@as(?usize, 15), keptReading());
    try std.testing.expect(hugeFreeFor(7));
    try std.testing.expectEqual(@as(?usize, 10), keptReading());
    // The reading kept now says 10: too few for 3 and 8 more.
    try std.testing.expect(!hugeFreeFor(3));
    try std.testing.expectEqual(before + 3, buddyinfo_reads);
}

test "on Linux, with memory fragmented, no block, segment, span segment, or growth asks for huge pages" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_fragmented);
    defer useBuddyinfoForTest(null);
    try std.testing.expect(!hugeFree());
    var h = testHeap();
    const mib: usize = 1 << 20;
    const big = allocLarge(&h, 16 * mib).?;
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(big)));
    const span = allocLarge(&h, 8 * mib).?;
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(span)));
    freeLarge(&h, span, 8 * mib);
    freeLarge(&h, big, 16 * mib);
    trimAllForTest(&h);
    trimAllForTest(heap().?);
    const m = try allocator.alloc(u8, 8 * mib);
    const g = allocator.remap(m, 32 * mib).?;
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(g.ptr)));
    allocator.free(g);
    const mine = try allocator.alloc(u8, prefault_big);
    defer allocator.free(mine);
    var busy = testHeap();
    busy.taken = prefault_big;
    const p = busy.newPage(0).?;
    try std.testing.expect(faultsAhead(&busy));
    try std.testing.expect(!try advisedHugeForTest(p));
}

test "on Linux a burst of Tables takes ranges of one region, 2 MiB aligned, with one reading of /proc/buddyinfo, and gives them back to the region's rest" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_fragmented);
    defer useBuddyinfoForTest(null);
    const mine = try allocator.alloc(u8, prefault_big);
    defer allocator.free(mine);
    clock_for_test = 1 << 40;
    defer clock_for_test = null;
    const reads = buddyinfo_reads;
    const next = table_next.*;
    var got: [43][*]u8 = undefined;
    for (&got, 0..) |*g, i| {
        g.* = reserveTable((i + 1) * (3 << 20) + 4096).?;
        try std.testing.expectEqual(@as(usize, 0), @intFromPtr(g.*) % huge_page);
    }
    try std.testing.expectEqual(reads + 1, buddyinfo_reads);
    try std.testing.expect(table_region_count.* >= 1);
    // Given back in another order than taken, they join one another and
    // then the region's rest.
    for (got, 0..) |g, i| if (i % 2 == 1) try std.testing.expect(unreserveTable(g, (i + 1) * (3 << 20) + 4096));
    try std.testing.expect(table_free_count.* > 0);
    for (got, 0..) |g, i| if (i % 2 == 0) try std.testing.expect(unreserveTable(g, (i + 1) * (3 << 20) + 4096));
    try std.testing.expectEqual(@as(usize, 0), table_free_count.*);
    if (next != 0) try std.testing.expectEqual(next, table_next.*);
}

test "on Linux a Table's range given back has its pages back with the system, and the next Table that takes it reads zeros" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_fragmented);
    defer useBuddyinfoForTest(null);
    const mib: usize = 1 << 20;
    const a = reserveTable(6 * mib).?;
    const b = reserveTable(4 * mib).?;
    @memset(a[0 .. 6 * mib], 7);
    try std.testing.expectEqual(@as(usize, 6 * mib), try residentForTest(a, 6 * mib));
    // `a` is not at the region's rest, so its range is kept apart.
    try std.testing.expect(unreserveTable(a, 6 * mib));
    try std.testing.expectEqual(@as(usize, 0), try residentForTest(a, 6 * mib));
    const c = reserveTable(5 * mib + 4096).?;
    try std.testing.expectEqual(a, c);
    for (c[0 .. 6 * mib]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    try std.testing.expect(unreserveTable(c, 5 * mib + 4096));
    try std.testing.expect(unreserveTable(b, 4 * mib));
    try std.testing.expectEqual(@as(usize, 0), table_free_count.*);
    // A mapping of its own is not the Tables'.
    var own: [4096]u8 align(4096) = undefined;
    try std.testing.expect(!unreserveTable(&own, own.len));
}

test "on Linux a Table's range past its first 2 MiB asks for huge pages while 2 MiB blocks are free to spare, keeps the advice once given back, and asks for small pages again for a Table that takes it with none to spare" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    const mine = try allocator.alloc(u8, prefault_big);
    defer allocator.free(mine);
    const lead = leadForTest();
    defer lead.end();
    const mib: usize = 1 << 20;
    const t = reserveTable(24 * mib).?;
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(t)));
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(t) + 2 * mib));
    const small = reserveTable(2 * mib).?;
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(small)));
    try std.testing.expect(unreserveTable(t, 24 * mib));
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(t) + 2 * mib));
    useBuddyinfoForTest(buddyinfo_partly);
    const u = reserveTable(24 * mib).?;
    try std.testing.expectEqual(@intFromPtr(t), @intFromPtr(u));
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(u) + 2 * mib));
    try std.testing.expect(unreserveTable(u, 24 * mib));
    try std.testing.expect(unreserveTable(small, 2 * mib));
    try std.testing.expectEqual(@as(usize, 0), table_free_count.*);
}

test "on Linux a Table of a heap that does little waits to ask for huge pages until its heap does much; one given back waits no more, and one too many asks at once" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    const mib: usize = 1 << 20;
    // This thread's heap, as one that has taken nothing beside others
    // that have: it neither leads nor is big.
    const me = heap().?;
    const was_taken = me.taken;
    const was_all = taken_all.fetchAdd(segment_size, .monotonic);
    defer {
        me.taken = was_taken;
        taken_all.store(was_all, .monotonic);
    }
    me.taken = 0;
    try std.testing.expect(!faultsAhead(me));

    const t = reserveTable(24 * mib).?;
    const gone = reserveTable(24 * mib).?;
    try std.testing.expect(me.tables_wait);
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(t) + 2 * mib));
    try std.testing.expect(unreserveTable(gone, 24 * mib));
    me.took(prefault_big);
    try std.testing.expect(!me.tables_wait);
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(t) + 2 * mib));
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(t)));
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(gone) + 2 * mib));
    // The heap now does much, beside others that do too: new Tables wait
    // for its next take from the system, and ask together.
    _ = taken_all.fetchAdd(prefault_big, .monotonic);
    try std.testing.expect(faultsAhead(me) and !leads(me));
    const now = reserveTable(24 * mib).?;
    const next = reserveTable(40 * mib).?;
    try std.testing.expect(me.tables_wait);
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(now) + 2 * mib));
    me.took(segment_size);
    try std.testing.expect(!me.tables_wait);
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(now) + 2 * mib));
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(next) + 39 * mib));
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(next)));
    try std.testing.expect(unreserveTable(next, 40 * mib));
    try std.testing.expect(unreserveTable(now, 24 * mib));
    // A heap that does the program's work alone asks as it reserves.
    const lead = leadForTest();
    try std.testing.expect(leads(me));
    const alone = reserveTable(24 * mib).?;
    try std.testing.expect(!me.tables_wait);
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(alone) + 2 * mib));
    try std.testing.expect(unreserveTable(alone, 24 * mib));
    lead.end();
    try std.testing.expect(unreserveTable(t, 24 * mib));

    // Memory fragmented when the heap comes to do much: no ask.
    me.taken = 0;
    useBuddyinfoForTest(buddyinfo_partly);
    const late = reserveTable(24 * mib).?;
    try std.testing.expect(me.tables_wait);
    me.took(prefault_big);
    try std.testing.expect(!me.tables_wait);
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(late) + 2 * mib));
    try std.testing.expect(unreserveTable(late, 24 * mib));

    // One Table past those that may wait asks at once.
    me.taken = 0;
    useBuddyinfoForTest(buddyinfo_plenty);
    var waiting: [table_waiting_max]([*]u8) = undefined;
    for (&waiting) |*w| w.* = reserveTable(3 * mib).?;
    try std.testing.expectEqual(table_waiting_max, table_waiting_count.*);
    const over = reserveTable(3 * mib).?;
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(over) + 2 * mib));
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(waiting[0]) + 2 * mib));
    me.took(prefault_big);
    try std.testing.expectEqual(@as(usize, 0), table_waiting_count.*);
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(waiting[0]) + 2 * mib));
    for (waiting) |w| try std.testing.expect(unreserveTable(w, 3 * mib));
    try std.testing.expect(unreserveTable(over, 3 * mib));
    try std.testing.expectEqual(@as(usize, 0), table_free_count.*);
}

/// Test only: this thread's heap does the program's work alone
/// (`leads`) until `end`, so its Tables ask for huge pages as they are
/// reserved (`tableWaits`).
fn leadForTest() struct {
    h: *Heap,
    was: usize,
    fn end(l: @This()) void {
        l.h.taken = l.was;
    }
} {
    const h = heap().?;
    const was = h.taken;
    h.taken = @max(was, taken_all.load(.monotonic));
    return .{ .h = h, .was = was };
}

/// /sys/kernel/mm/transparent_hugepage/`enabled` and `defrag` for the
/// tests, as Linux writes them, each mode in brackets.
const thp_enabled_madvise = "always [madvise] never\n";
const thp_enabled_always = "[always] madvise never\n";
const thp_enabled_never = "always madvise [never]\n";
fn thpDefragForTest(comptime mode: []const u8) []const u8 {
    return comptime text: {
        var text: []const u8 = "";
        for ([_][]const u8{ "always", "defer", "defer+madvise", "madvise", "never" }, 0..) |m, i| {
            text = text ++ (if (i > 0) " " else "") ++ (if (std.mem.eql(u8, m, mode)) "[" ++ m ++ "]" else m);
        }
        break :text text ++ "\n";
    };
}

test "the mode for huge pages is the word in brackets of `enabled` and `defrag`, and files that name none read as `madvise`" {
    const pup = thpModeOf(thp_enabled_madvise, "", thpDefragForTest("madvise"));
    try std.testing.expect(!pup.off and !pup.by_default and pup.advice_stalls);
    const always = thpModeOf(thp_enabled_always, "", thpDefragForTest("madvise"));
    try std.testing.expect(!always.off and always.by_default and always.advice_stalls);
    try std.testing.expect(thpModeOf(thp_enabled_never, "", thpDefragForTest("madvise")).off);
    inline for ([_][]const u8{ "always", "madvise", "defer+madvise" }) |d| try std.testing.expect(thpModeOf(thp_enabled_madvise, "", thpDefragForTest(d)).advice_stalls);
    try std.testing.expect(!thpModeOf(thp_enabled_madvise, "", thpDefragForTest("defer")).advice_stalls);
    try std.testing.expect(!thpModeOf(thp_enabled_madvise, "", thpDefragForTest("never")).advice_stalls);
    // A host with no transparent huge pages, or that hides /sys, has no
    // files to read.
    try std.testing.expectEqual(pup, thpModeOf("", "", ""));
    try std.testing.expectEqual(pup, thpModeOf("[madvise", "", "madvise]"));
    // The mode of 2 MiB pages, where Linux has its file, is its own
    // unless it is `inherit`.
    const inherit = "always [inherit] madvise never\n";
    try std.testing.expectEqual(pup, thpModeOf(thp_enabled_madvise, inherit, thpDefragForTest("madvise")));
    try std.testing.expect(thpModeOf(thp_enabled_madvise, "always inherit madvise [never]\n", thpDefragForTest("madvise")).off);
    try std.testing.expect(thpModeOf(thp_enabled_never, "[always] inherit madvise never\n", thpDefragForTest("madvise")).by_default);
    try std.testing.expectEqual(always, thpModeOf(thp_enabled_always, inherit, thpDefragForTest("madvise")));
    // A mode is never 0, which `thp_mode` keeps for unread.
    try std.testing.expect(@as(u8, @bitCast(thpModeOf(thp_enabled_never, "", thpDefragForTest("never")))) != 0);
}

test "a range asks for huge pages under `madvise`, with the test only where a fault would compact; asks for small ones only under `always`; and asks for nothing under `never`" {
    const huge, const small = .{ Want.huge, Want.small };
    // pup's mode: as before the mode was read.
    inline for ([_][]const u8{ "madvise", "defer+madvise", "always" }) |d| {
        const m = thpModeOf(thp_enabled_madvise, "", thpDefragForTest(d));
        try std.testing.expectEqual(Advice.huge_if_free, adviceFor(m, huge));
        try std.testing.expectEqual(Advice.nothing, adviceFor(m, small));
    }
    inline for ([_][]const u8{ "defer", "never" }) |d| {
        const m = thpModeOf(thp_enabled_madvise, "", thpDefragForTest(d));
        try std.testing.expectEqual(Advice.huge, adviceFor(m, huge));
        try std.testing.expectEqual(Advice.nothing, adviceFor(m, small));
    }
    inline for ([_][]const u8{ "madvise", "defer+madvise", "always" }) |d| {
        const m = thpModeOf(thp_enabled_always, "", thpDefragForTest(d));
        try std.testing.expectEqual(Advice.nothing, adviceFor(m, huge));
        try std.testing.expectEqual(Advice.small, adviceFor(m, small));
    }
    inline for ([_][]const u8{ "defer", "never" }) |d| {
        const m = thpModeOf(thp_enabled_always, "", thpDefragForTest(d));
        try std.testing.expectEqual(Advice.nothing, adviceFor(m, huge));
        try std.testing.expectEqual(Advice.small, adviceFor(m, small));
    }
    inline for ([_][]const u8{ "always", "defer", "defer+madvise", "madvise", "never" }) |d| {
        const m = thpModeOf(thp_enabled_never, "", thpDefragForTest(d));
        for ([_]Want{ huge, small }) |w| try std.testing.expectEqual(Advice.nothing, adviceFor(m, w));
    }
}

/// A reading of /proc/buddyinfo for the tests from a host of two nodes:
/// node 0 has 10 free 2 MiB blocks outside its `DMA` zone, and node 1
/// 300.
const buddyinfo_two_nodes =
    \\Node 0, zone      DMA      0      0      0      0      0      0      0      0      1      1      2
    \\Node 0, zone    DMA32    211    395    378    717    515    367    336    236    159      3      0
    \\Node 0, zone   Normal 1359150  17930   6222   5728   3186   1669   1392   3119   2467      5      1
    \\Node 1, zone   Normal 364636 108634  62179  57000  38809  19951   4972   7065   2464    200     50
    \\
;

test "free 2 MiB blocks are counted on the asking thread's node only, and on every node where the node is not known or has no memory" {
    try std.testing.expectEqual(@as(usize, 10), freeHugeBlocks(buddyinfo_two_nodes, 0, true));
    try std.testing.expectEqual(@as(usize, 300), freeHugeBlocks(buddyinfo_two_nodes, 1, true));
    try std.testing.expectEqual(@as(usize, 310), freeHugeBlocks(buddyinfo_two_nodes, null, true));
    try std.testing.expectEqual(@as(usize, 310), freeHugeBlocks(buddyinfo_two_nodes, 2, true));
    // A host of one node counts the same, whichever node is asked.
    try std.testing.expectEqual(@as(usize, 319), freeHugeBlocks(buddyinfo_plenty, 0, true));
    try std.testing.expectEqual(@as(usize, 319), freeHugeBlocks(buddyinfo_plenty, 1, true));
    // A reading that may be cut short, with no line of the node asked,
    // counts none, not the other nodes'.
    const cut = buddyinfo_two_nodes[0..std.mem.indexOf(u8, buddyinfo_two_nodes, "Node 1").?];
    try std.testing.expectEqual(@as(usize, 0), freeHugeBlocks(cut, 1, false));
    try std.testing.expectEqual(@as(usize, 10), freeHugeBlocks(cut, 0, false));
    try std.testing.expectEqual(@as(usize, 0), freeHugeBlocks(buddyinfo_two_nodes, 2, false));
    try std.testing.expect(!oneNode(buddyinfo_two_nodes));
    try std.testing.expect(oneNode(buddyinfo_plenty));
    try std.testing.expect(oneNode(""));
    try std.testing.expectEqual(@as(?usize, 1), nodeOf("Node 1, zone   Normal 1 2 3"));
    try std.testing.expectEqual(@as(?usize, null), nodeOf("zone Normal"));
}

test "on Linux a kept reading of a host of two nodes answers only a thread on the node it counted, and one of a host of one node answers any" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_two_nodes);
    defer useBuddyinfoForTest(null);
    clock_for_test = 1 << 40;
    defer clock_for_test = null;
    const before = buddyinfo_reads;
    // Node 0 has 10 free, too few for a Table; node 1 has 300.
    node_for_test = 0;
    try std.testing.expect(!hugeFree());
    try std.testing.expect(!hugeFree());
    try std.testing.expectEqual(before + 1, buddyinfo_reads);
    node_for_test = 1;
    try std.testing.expect(hugeFree());
    try std.testing.expect(hugeFree());
    try std.testing.expectEqual(before + 2, buddyinfo_reads);
    // A segment on node 0 needs 2 and 8 more: node 1's reading does not
    // answer it.
    node_for_test = 0;
    try std.testing.expect(hugeFreeFor(2));
    try std.testing.expectEqual(@as(?usize, 8), keptReading());
    try std.testing.expectEqual(before + 3, buddyinfo_reads);
    useBuddyinfoForTest(buddyinfo_idle);
    node_for_test = 0;
    const one = buddyinfo_reads;
    try std.testing.expect(hugeFree());
    node_for_test = 1;
    try std.testing.expect(hugeFree());
    try std.testing.expectEqual(one + 1, buddyinfo_reads);
}

test "on Linux under `never` nothing asks for huge pages and /proc/buddyinfo is not read" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    useThpForTest(thp_enabled_never, thpDefragForTest("madvise"));
    const before = buddyinfo_reads;
    try std.testing.expect(!hugeFree());
    const mine = try allocator.alloc(u8, prefault_big);
    defer allocator.free(mine);
    var busy = testHeap();
    busy.taken = prefault_big;
    const p = busy.newPage(0).?;
    try std.testing.expect(!try advisedHugeForTest(p));
    var h = testHeap();
    const mib: usize = 1 << 20;
    const big = allocLarge(&h, 16 * mib).?;
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(big)));
    try std.testing.expect(!try advisedSmallForTest(@intFromPtr(big)));
    const span = allocLarge(&h, 8 * mib).?;
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(span)));
    try std.testing.expect(!try advisedSmallForTest(@intFromPtr(span)));
    freeLarge(&h, span, 8 * mib);
    freeLarge(&h, big, 16 * mib);
    trimAllForTest(&h);
    const t = reserveTable(24 * mib).?;
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(t) + 2 * mib));
    try std.testing.expect(unreserveTable(t, 24 * mib));
    try std.testing.expectEqual(before, buddyinfo_reads);
}

test "on Linux under `madvise` with `defrag` `defer`, where no fault compacts, segments, span segments, large blocks, and Tables ask for huge pages with memory fragmented and no reading" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_fragmented);
    defer useBuddyinfoForTest(null);
    useThpForTest(thp_enabled_madvise, thpDefragForTest("defer"));
    const before = buddyinfo_reads;
    try std.testing.expect(hugeFree());
    const mine = try allocator.alloc(u8, prefault_big);
    defer allocator.free(mine);
    var busy = testHeap();
    busy.taken = prefault_big;
    const p = busy.newPage(0).?;
    try std.testing.expect(try advisedHugeForTest(p));
    var h = testHeap();
    const mib: usize = 1 << 20;
    const big = allocLarge(&h, 16 * mib).?;
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(big)));
    const span = allocLarge(&h, 8 * mib).?;
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(span)));
    freeLarge(&h, span, 8 * mib);
    freeLarge(&h, big, 16 * mib);
    trimAllForTest(&h);
    const lead = leadForTest();
    defer lead.end();
    const t = reserveTable(24 * mib).?;
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(t) + 2 * mib));
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(t)));
    try std.testing.expect(unreserveTable(t, 24 * mib));
    try std.testing.expectEqual(before, buddyinfo_reads);
}

test "on Linux under `always` nothing asks for huge pages, what should keep small pages asks for them, and a Table given back asks for nothing again" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    useThpForTest(thp_enabled_always, thpDefragForTest("madvise"));
    const before = buddyinfo_reads;
    try std.testing.expect(!hugeFree());
    // A segment asks for nothing, of a heap that faults in ahead or not.
    const mine = try allocator.alloc(u8, prefault_big);
    defer allocator.free(mine);
    var busy = testHeap();
    busy.taken = prefault_big;
    const p = busy.newPage(0).?;
    try std.testing.expect(!try advisedHugeForTest(p));
    try std.testing.expect(!try advisedSmallForTest(p));
    var lone = testHeap();
    const q = lone.newPage(0).?;
    try std.testing.expect(!faultsAhead(&lone));
    try std.testing.expect(!try advisedHugeForTest(q));
    try std.testing.expect(!try advisedSmallForTest(q));
    // A block of 16 MiB asks for nothing, and so does the span segment
    // of one of 8 MiB.
    var h = testHeap();
    const mib: usize = 1 << 20;
    const big = allocLarge(&h, 16 * mib).?;
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(big)));
    try std.testing.expect(!try advisedSmallForTest(@intFromPtr(big)));
    const small = allocLarge(&h, 8 * mib).?;
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(small)));
    try std.testing.expect(!try advisedSmallForTest(@intFromPtr(small)));
    freeLarge(&h, big, 16 * mib);
    freeLarge(&h, small, 8 * mib);
    trimAllForTest(&h);
    try std.testing.expectEqual(before, buddyinfo_reads);
    // A Table's first 2 MiB ask for small pages. Given back, its range is
    // mapped afresh: it asks for nothing, and its pages are back with
    // the system, so it reads zeros.
    const t = reserveTable(24 * mib).?;
    try std.testing.expect(try advisedSmallForTest(@intFromPtr(t)));
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(t) + 2 * mib));
    @memset(t[0 .. 24 * mib], 7);
    try std.testing.expect(unreserveTable(t, 24 * mib));
    try std.testing.expectEqual(@as(usize, 0), try residentForTest(t, 8 * mib));
    for ([_]usize{ 0, 2 * mib, 23 * mib }) |off| {
        try std.testing.expect(!try advisedSmallForTest(@intFromPtr(t) + off));
        try std.testing.expect(!try advisedHugeForTest(@intFromPtr(t) + off));
    }
    for (t[0 .. 24 * mib]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    // The next Table, wherever it is placed, asks the same.
    const v = reserveTable(24 * mib).?;
    try std.testing.expect(try advisedSmallForTest(@intFromPtr(v)));
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(v) + 2 * mib));
    try std.testing.expect(unreserveTable(v, 24 * mib));
    try std.testing.expectEqual(before, buddyinfo_reads);
    // A span of 8 MiB grown to 32 MiB is copied into a mapping of its
    // own, which asks for nothing, as a new one does.
    trimAllForTest(heap().?);
    const m = try allocator.alloc(u8, 8 * mib);
    try std.testing.expect(!try advisedSmallForTest(@intFromPtr(m.ptr)));
    const g = allocator.remap(m, 32 * mib).?;
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(g.ptr)));
    try std.testing.expect(!try advisedSmallForTest(@intFromPtr(g.ptr)));
    try std.testing.expectEqual(before, buddyinfo_reads);
    allocator.free(g);
}

test "on Linux under `always` a Table's range that cannot be mapped afresh is filled with a mapping no access touches, or kept as a hole no Table is taken from, and is never handed out again" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    useThpForTest(thp_enabled_always, thpDefragForTest("madvise"));
    defer table_remap_fails_for_test = .no;
    const mib: usize = 1 << 20;
    const live = table_live.load(.monotonic);
    // The mapping afresh fails and leaves a hole, which is filled.
    table_remap_fails_for_test = .remap;
    const t = reserveTable(4 * mib).?;
    @memset(t[0 .. 4 * mib], 7);
    const holes = table_hole_count.*;
    try std.testing.expect(unreserveTable(t, 4 * mib));
    try std.testing.expect(!try vmFlagForTest(@intFromPtr(t), "rd"));
    try std.testing.expect(!try vmFlagForTest(@intFromPtr(t) + 4 * mib - 1, "wr"));
    try std.testing.expectEqual(holes, table_hole_count.*);
    // Neither filling it can: the hole is kept, and a mapping the system
    // later puts there is not taken for a Table's.
    table_remap_fails_for_test = .and_plug;
    const u = reserveTable(4 * mib).?;
    try std.testing.expect(u != t);
    try std.testing.expect(unreserveTable(u, 4 * mib));
    try std.testing.expectEqual(holes + 1, table_hole_count.*);
    // The hole is empty: a mapping that may not replace another fits.
    const other = try std.posix.mmap(u, 4096, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .FIXED_NOREPLACE = true }, -1, 0);
    defer std.posix.munmap(other);
    try std.testing.expect(!unreserveTable(other.ptr, other.len));
    // Neither range is handed out again.
    table_remap_fails_for_test = .no;
    var got: [4][*]u8 = undefined;
    for (&got) |*g| {
        g.* = reserveTable(4 * mib).?;
        try std.testing.expect(g.* != t and g.* != u);
    }
    try std.testing.expectEqual(live + got.len, table_live.load(.monotonic));
    // What `os.exit` would unmap holds each Table's range, and not the
    // hole, where the system may have mapped anything.
    var buf: [exit_ranges_max]Range = undefined;
    const ex = exitRanges(&buf);
    for (ex.ranges) |r| try std.testing.expect(r.start + r.len <= @intFromPtr(u) or @intFromPtr(u) + 4 * mib <= r.start);
    for (got) |g| {
        var covered = false;
        for (ex.ranges[ex.dense..]) |r| covered = covered or (r.start <= @intFromPtr(g) and @intFromPtr(g) + 4 * mib <= r.start + r.len);
        try std.testing.expect(covered);
    }
    for (got) |g| try std.testing.expect(unreserveTable(g, 4 * mib));
    try std.testing.expectEqual(live, table_live.load(.monotonic));
}

test "on the Mac Tables take ranges of one region, and a range given back reads zeros for the next Table" {
    if (!builtin.os.tag.isDarwin()) return error.SkipZigTest;
    const mib: usize = 1 << 20;
    const live = table_live.load(.monotonic);
    const a = reserveTable(6 * mib).?;
    const b = reserveTable(24 * mib).?;
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(a) % huge_page);
    try std.testing.expect(table_region_count.* >= 1);
    try std.testing.expectEqual(live + 2, table_live.load(.monotonic));
    @memset(a[0 .. 6 * mib], 7);
    b[24 * mib - 1] = 9;
    // `a` is not at the region's rest, so its range is kept apart, and
    // the next Table that fits takes it, as zeros.
    try std.testing.expect(unreserveTable(a, 6 * mib));
    const c = reserveTable(5 * mib + 4096).?;
    try std.testing.expectEqual(a, c);
    for (c[0 .. 6 * mib]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    // Both lie within what `os.exit` would unmap.
    var buf: [exit_ranges_max]Range = undefined;
    const got = exitRanges(&buf);
    var covered: usize = 0;
    for (got.ranges[got.dense..]) |r| {
        if (r.start <= @intFromPtr(c) and @intFromPtr(c) + 6 * mib <= r.start + r.len) covered += 1;
        if (r.start <= @intFromPtr(b) and @intFromPtr(b) + 24 * mib <= r.start + r.len) covered += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), covered);
    try std.testing.expect(unreserveTable(c, 5 * mib + 4096));
    try std.testing.expect(unreserveTable(b, 24 * mib));
    try std.testing.expectEqual(live, table_live.load(.monotonic));
    var own: [4096]u8 align(4096) = undefined;
    try std.testing.expect(!unreserveTable(&own, own.len));
}

/// The bytes of the `len` at `p` resident in memory (`mincore`).
fn residentForTest(p: [*]u8, len: usize) !usize {
    const pages = len / std.heap.pageSize();
    var vec: [4096]u8 = undefined;
    if (pages > vec.len) return error.TooLong;
    const rc: isize = @bitCast(std.os.linux.syscall3(.mincore, @intFromPtr(p), len, @intFromPtr(&vec)));
    if (rc < 0) return error.NoMincore;
    var n: usize = 0;
    for (vec[0..pages]) |v| n += v & 1;
    return n * std.heap.pageSize();
}

/// Whether the mapping that holds `p` asks for huge pages: its `VmFlags`
/// in /proc/self/smaps name `hg`.
fn advisedHugeForTest(p: usize) !bool {
    return vmFlagForTest(p, "hg");
}

/// Whether the mapping that holds `p` asks for small pages: its
/// `VmFlags` name `nh`.
fn advisedSmallForTest(p: usize) !bool {
    return vmFlagForTest(p, "nh");
}

/// Whether the `VmFlags` of the mapping that holds `p`, in
/// /proc/self/smaps, name `flag`.
fn vmFlagForTest(p: usize, flag: []const u8) !bool {
    // A file of /proc reads as empty to a reader that trusts its size,
    // so it is read to its end here.
    const linux = std.os.linux;
    const fd: i32 = @intCast(@as(isize, @bitCast(linux.open("/proc/self/smaps", .{}, 0))));
    if (fd < 0) return error.NoSmaps;
    defer _ = linux.close(fd);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(std.testing.allocator);
    while (true) {
        try buf.ensureUnusedCapacity(std.testing.allocator, 64 << 10);
        const n: isize = @bitCast(linux.read(fd, buf.unusedCapacitySlice().ptr, buf.unusedCapacitySlice().len));
        if (n < 0) return error.NoSmaps;
        if (n == 0) break;
        buf.items.len += @intCast(n);
    }
    const smaps = buf.items;
    var lines = std.mem.splitScalar(u8, smaps, '\n');
    var inside = false;
    while (lines.next()) |line| {
        if (std.mem.indexOfScalar(u8, line, '-')) |dash| if (std.mem.indexOfScalar(u8, line, ' ')) |sp| if (dash < sp) {
            const lo = std.fmt.parseInt(usize, line[0..dash], 16) catch continue;
            const hi = std.fmt.parseInt(usize, line[dash + 1 .. sp], 16) catch continue;
            inside = lo <= p and p < hi;
            continue;
        };
        if (inside and std.mem.startsWith(u8, line, "VmFlags:")) {
            var flags = std.mem.tokenizeScalar(u8, line["VmFlags:".len..], ' ');
            while (flags.next()) |f| if (std.mem.eql(u8, f, flag)) return true;
            return false;
        }
    }
    return error.NoMapping;
}

test "an idle heap gives back its kept large blocks' pages and, on Linux, its wholly free pages, which serve any class again, zeroed" {
    var h = testHeap();
    var other = testHeap();
    // A heap that faults in ahead keeps a large block resident; trimmed,
    // it keeps it cold.
    h.taken = prefault_big;
    const big = allocLarge(&h, 1 << 20).?;
    freeLarge(&h, big, 1 << 20);
    try std.testing.expectEqual(@as(usize, 1 << 20), h.spans.warm.bytes);
    // Three pages' worth of 1 KiB blocks, written: all of the first two
    // freed, one of them by another thread, and one of the third kept.
    const c = classOf(1024, .@"8").?;
    const per = page_size / classSize(c);
    var blocks: [3 * 64][*]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 64), per);
    // The class's first blocks, in the page classes share, which no trim
    // gives back, stay handed out.
    for (0..starter_len / classSize(c)) |_| _ = h.alloc(c).?;
    for (&blocks) |*p| {
        p.* = h.alloc(c).?;
        @memset(p.*[0..1024], 0x5a);
    }
    const first = @intFromPtr(blocks[0]);
    for (blocks[0 .. 2 * per - 1]) |p| h.freeSmall(p, c);
    other.freeSmall(blocks[2 * per - 1], c);
    other.outgoing[c].flush(c);
    for (blocks[2 * per + 1 ..]) |p| h.freeSmall(p, c);
    const given = trimHeap(&h);
    try std.testing.expectEqual(@as(usize, 0), h.spans.warm.bytes);
    try std.testing.expectEqual(@as(usize, 1 << 20), h.spans.cold.bytes);
    if (builtin.os.tag == .linux) {
        try std.testing.expectEqual((1 << 20) - std.heap.pageSize() + 2 * page_size, given);
        // A class never used takes a page given back, which reads zero.
        const d = classOf(8 << 10, .@"8").?;
        const q = @intFromPtr(h.alloc(d).?);
        try std.testing.expect(q >= first and q < first + 2 * page_size);
        for (@as([*]const u8, @ptrFromInt(q))[0 .. 8 << 10]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
        // The third page's free blocks are still on the list.
        try std.testing.expectEqual(@intFromPtr(blocks[3 * per - 1]), @intFromPtr(h.alloc(c).?));
    }
    try std.testing.expect(h.donor.load(.monotonic));
    h.donor.store(false, .monotonic);
    _ = donors.fetchSub(1, .monotonic);
    trimAllForTest(&h);
}

test "a trim gives away a free list whole, in its order, with the blocks other threads freed into the heap after it" {
    var h = testHeap();
    var other = testHeap();
    const c = classOf(64, .@"8").?;
    var blocks: [9][*]u8 = undefined;
    for (&blocks) |*p| p.* = h.alloc(c).?;
    for (blocks[0..6]) |p| h.freeSmall(p, c);
    _ = trimHeap(&h);
    other.freeSmall(blocks[6], c);
    other.outgoing[c].flush(c);
    // Its list as the first trim gave it away, with the block another
    // thread freed since on top: the second trim keeps its order, as it
    // rewrites no block's link but a list's last.
    _ = trimHeap(&h);
    try expectRemote(&h, c, &blocks, &.{ 6, 5, 4, 3, 2, 1, 0 });
    // Taken back by an allocation, then trimmed with a block another
    // thread freed meanwhile: that block follows the list.
    try std.testing.expectEqual(@intFromPtr(blocks[6]), @intFromPtr(h.alloc(c).?));
    other.freeSmall(blocks[7], c);
    other.outgoing[c].flush(c);
    _ = trimHeap(&h);
    try expectRemote(&h, c, &blocks, &.{ 5, 4, 3, 2, 1, 0, 7 });
    h.donor.store(false, .monotonic);
    _ = donors.fetchSub(1, .monotonic);
}

/// `h`'s remote list of class `c` is `blocks` in the order `want` gives.
fn expectRemote(h: *Heap, c: usize, blocks: []const [*]u8, want: []const usize) !void {
    var b = h.remote[c].load(.monotonic);
    for (want) |i| {
        try std.testing.expectEqual(@intFromPtr(blocks[i]), @intFromPtr(b.?));
        b = b.?.next;
    }
    try std.testing.expectEqual(@as(?*Block, null), b);
}

test "a heap is worth trimming once it has grown by half since its last trim, and a segment at least, or taken a segment since it was made" {
    var h = testHeap();
    try std.testing.expect(!worthTrimming(&h));
    h.taken = segment_size;
    try std.testing.expect(worthTrimming(&h));
    _ = trimHeap(&h);
    try std.testing.expect(!worthTrimming(&h));
    h.taken += segment_size - 1;
    try std.testing.expect(!worthTrimming(&h));
    h.taken += 1;
    try std.testing.expect(worthTrimming(&h));
    // A big heap grows by half of what it held at its last trim.
    h.taken = 64 * segment_size;
    _ = trimHeap(&h);
    h.taken += 32 * segment_size - 1;
    try std.testing.expect(!worthTrimming(&h));
    h.taken += 1;
    try std.testing.expect(worthTrimming(&h));
    h.donor.store(false, .monotonic);
    _ = donors.fetchSub(1, .monotonic);
}

test "a heap's first blocks of its classes up to starter_max share pages, aligned as their own would be, which no trim gives back" {
    var h = testHeap();
    var blocks: [class_count][*]u8 = undefined;
    var n: usize = 0;
    while (classSize(n) <= starter_max) : (n += 1) {
        const size = classSize(n);
        blocks[n] = h.alloc(n).?;
        // Aligned to the largest power of two that divides its size,
        // as any request its class serves is.
        const a = @as(usize, 1) << @intCast(@ctz(size));
        try std.testing.expectEqual(@as(usize, 0), @intFromPtr(blocks[n]) % a);
        @memset(blocks[n][0..size], 0x5a);
    }
    try std.testing.expectEqual(@as(usize, 56), n);
    // The header's page, and seven pages where each class took its own.
    const s = segmentOf(blocks[0]);
    try std.testing.expectEqual(1 + n * starter_len / page_size, s.used);
    try std.testing.expectEqual(@as(u64, 0xfe), s.starter);
    // A class's blocks past its first range take a page of its own.
    const c = classOf(64, .@"8").?;
    var last: [*]u8 = blocks[c];
    for (0..starter_len / classSize(c)) |_| last = h.alloc(c).?;
    try std.testing.expectEqual(@as(usize, 0), (@intFromPtr(last) - @intFromPtr(s)) % page_size);
    try std.testing.expectEqual(1 + n * starter_len / page_size + 1, s.used);
    // Every block freed, a trim gives back no page several classes share.
    h.freeSmall(last, c);
    for (blocks[0..n], 0..) |p, k| h.freeSmall(p, k);
    _ = trimHeap(&h);
    try std.testing.expectEqual(@as(u64, 0), s.released & s.starter);
    h.donor.store(false, .monotonic);
    _ = donors.fetchSub(1, .monotonic);
    trimAllForTest(&h);
}

/// Give back every block `h` keeps, and forget its free spans and its
/// span segment, which stay as if handed out, so its next span is the
/// first of a new segment.
fn trimAllForTest(h: *Heap) void {
    for ([_]*Kept{ &h.kept, &h.cold }) |k| while (lastHeld(k)) |j| {
        const f = unkeep(k, j, 0).?;
        unmapLarge(@intFromPtr(f), f.len);
    };
    const sp = &h.spans;
    for ([_]*SpanBins{ &sp.warm, &sp.cold }) |bins| while (findSpan(bins, 1)) |p| {
        const seg = spanSegmentOf(p);
        const s = spanIndex(seg, p);
        handOutSpan(seg, s, unlinkSpan(sp, seg, s));
    };
    if (sp.segment) |seg| seg.used = span_units;
    sp.segment = null;
}

/// A run of 80,000 bytes in the test binary's read-only image, each its
/// index times 7.
const mapped_blob: [80_000]u8 = blk: {
    @setEvalBranchQuota(200_000);
    var b: [80_000]u8 = undefined;
    for (&b, 0..) |*x, i| x.* = @truncate(i *% 7);
    break :blk b;
};

test "on Linux and macOS a run of the executable maps privately: it reads the run's bytes, its writes are its own, and freeing it unmaps it" {
    if (!maps_files) return error.SkipZigTest;
    // Zig's own backend (a debug build) places the constant in writable
    // data, which `mapRun` copies, as it should; a debug build never maps.
    if (builtin.zig_backend != .stage2_llvm) return error.SkipZigTest;
    const run: []const u8 = mapped_blob[13..];
    const p = mapRun(run) orelse return error.TestUnexpectedResult;
    // The run's address within its page, so its alignment, is kept.
    try std.testing.expectEqual(@intFromPtr(run.ptr) % std.heap.pageSize(), @intFromPtr(p) % std.heap.pageSize());
    try std.testing.expectEqualSlices(u8, run, p[0..run.len]);
    try std.testing.expect(isMapped(p) and isMapped(p + run.len - 1));
    // A second mapping of the same run is apart from the first.
    const q = mapRun(run) orelse return error.TestUnexpectedResult;
    p[100] = 0xee;
    try std.testing.expectEqual(@as(u8, @truncate(113 *% 7)), q[100]);
    try std.testing.expectEqual(@as(u8, @truncate(113 *% 7)), mapped_blob[113]);
    // Growing it is the caller's copy; freeing it gives the pages back.
    try std.testing.expect(remap(undefined, p[0..run.len], .@"1", run.len * 2, 0) == null);
    free(undefined, p[0..run.len], .@"1", 0);
    try std.testing.expect(!isMapped(p));
    free(undefined, q[0..run.len], .@"1", 0);
    try std.testing.expectEqual(@as(usize, 0), mapped_count.load(.monotonic));
    // A run outside the image, or too short, is copied.
    var heap_run: [map_min]u8 = undefined;
    try std.testing.expect(mapRun(&heap_run) == null);
    try std.testing.expect(mapRun(mapped_blob[0 .. map_min - 1]) == null);
}

test "a large size under 16 MiB is its whole units, and every larger one its bucket's size" {
    var units: usize = 1;
    while (units < 1 << 18) : (units += 1) {
        const len = units * span_unit;
        if (len <= max_small) continue;
        // A span takes its length's units and no more.
        if (len < span_max) {
            try std.testing.expectEqual(len, largeSize(len));
            try std.testing.expectEqual(len, largeSize(len - span_unit + 1));
            try std.testing.expectEqual(0, mappedSize(len) % std.heap.pageSize());
            continue;
        }
        const size = largeSize(len);
        try std.testing.expect(size >= len);
        try std.testing.expectEqual(size, mappedSize(len));
        // The bucket a block of `size` falls in holds only blocks of
        // `size` or more, so a request takes any block of it.
        const k = largeBucket(size);
        try std.testing.expect(k == 0 or largeBucket(size - 1) < k);
    }
    // Trig's `ast.NodeRec` blocks, 34.5 KB, take 36 KiB, not 48.
    try std.testing.expectEqual(36 << 10, largeSize(34_500));
}

test "a record's block is aligned as its type, small or large" {
    // Every class's size, and two large blocks.
    const lens = comptime blk: {
        var l: [class_count + 2]usize = undefined;
        for (0..class_count) |c| l[c] = classSize(c);
        l[class_count] = max_small + 1;
        l[class_count + 1] = max_small + 4096;
        break :blk l;
    };
    inline for (.{ .@"8", .@"16", .@"64" }) |tag| {
        const a: std.mem.Alignment = tag;
        inline for (lens) |len| {
            const p = allocRecord(len, a).?;
            try std.testing.expect(@intFromPtr(p) % a.toByteUnits() == 0);
            freeRecord(p, len, a);
        }
    }
}

test "on Linux a reading of 8 free 2 MiB blocks or fewer withdraws the advice of every segment, span segment, and Table that asked for huge pages, once, and keeps what they hold" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    // After the tests of what asks: the withdrawal advises every range of
    // the regions, theirs among them.
    withdraws_for_test = true;
    defer withdraws_for_test = false;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    const mib: usize = 1 << 20;
    // A segment, a span segment, and a Table ask, with blocks to spare.
    const mine = try allocator.alloc(u8, prefault_big);
    defer allocator.free(mine);
    var busy = testHeap();
    busy.taken = prefault_big;
    const seg = busy.newPage(0).? & ~(segment_size - 1);
    var h = testHeap();
    const span = allocLarge(&h, 8 * mib).?;
    try std.testing.expect(isSpan(@intFromPtr(span)));
    const lead = leadForTest();
    defer lead.end();
    const t = reserveTable(24 * mib).?;
    @memset(t[0 .. 6 * mib], 7);
    const asked = [_]usize{ seg, @intFromPtr(span), @intFromPtr(t) + 2 * mib };
    for (asked) |p| try std.testing.expect(try advisedHugeForTest(p));
    const before = withdrawals_for_test;
    // 17 free: too few for a Table to ask, more than the floor.
    useBuddyinfoForTest(buddyinfo_low);
    try std.testing.expect(!hugeFree());
    try std.testing.expectEqual(before, withdrawals_for_test);
    for (asked) |p| try std.testing.expect(try advisedHugeForTest(p));
    // 2 free: each range that asked takes small pages from now on, and
    // keeps the pages it holds.
    useBuddyinfoForTest(buddyinfo_fragmented);
    try std.testing.expect(!hugeFree());
    try std.testing.expectEqual(before + 1, withdrawals_for_test);
    for (asked) |p| {
        try std.testing.expect(!try advisedHugeForTest(p));
        try std.testing.expect(try advisedSmallForTest(p));
    }
    try std.testing.expect(try advisedSmallForTest(@intFromPtr(t)));
    try std.testing.expectEqual(6 * mib, try residentForTest(t, 6 * mib));
    for (t[0 .. 6 * mib]) |byte| try std.testing.expectEqual(@as(u8, 7), byte);
    // Another reading at the floor, with nothing asked since: nothing to
    // withdraw.
    useBuddyinfoForTest(buddyinfo_fragmented);
    try std.testing.expect(!hugeFree());
    try std.testing.expectEqual(before + 1, withdrawals_for_test);
    // Blocks free again: a new Table asks, a withdrawn one does not ask
    // again, and a new segment's reading at the floor withdraws the new
    // Table's advice and asks for none of its own.
    useBuddyinfoForTest(buddyinfo_plenty);
    const u = reserveTable(24 * mib).?;
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(u) + 2 * mib));
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(t) + 2 * mib));
    useBuddyinfoForTest(buddyinfo_fragmented);
    var late = testHeap();
    late.taken = prefault_big;
    const q = late.newPage(0).?;
    try std.testing.expectEqual(before + 2, withdrawals_for_test);
    try std.testing.expect(!try advisedHugeForTest(@intFromPtr(u) + 2 * mib));
    try std.testing.expect(!try advisedHugeForTest(q));
    try std.testing.expect(unreserveTable(u, 24 * mib));
    try std.testing.expect(unreserveTable(t, 24 * mib));
    freeLarge(&h, span, 8 * mib);
    trimAllForTest(&h);
}

test "on Linux under `madvise` with `defrag` `defer`, and under `always`, no reading is taken, so no advice is withdrawn" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    withdraws_for_test = true;
    defer withdraws_for_test = false;
    useBuddyinfoForTest(buddyinfo_fragmented);
    defer useBuddyinfoForTest(null);
    const before = withdrawals_for_test;
    const reads = buddyinfo_reads;
    huge_asked.store(true, .monotonic);
    defer huge_asked.store(false, .monotonic);
    useThpForTest(thp_enabled_madvise, thpDefragForTest("defer"));
    try std.testing.expect(hugeFree());
    useThpForTest(thp_enabled_always, thpDefragForTest("madvise"));
    try std.testing.expect(!hugeFree());
    try std.testing.expectEqual(before, withdrawals_for_test);
    try std.testing.expectEqual(reads, buddyinfo_reads);
}

test "the keeper never collapses a kept Table's frontier piece or the piece behind it, and fills it ahead by a step: an eighth of what is written, from 16 to 256 KiB, doubled while the program outruns it; in its first piece none below 64 KiB written, then at most 32 KiB" {
    const page: usize = 4096;
    const mib: usize = 1 << 20;
    // Written to 9 MiB: the frontier is piece 4 and the lag piece 3, so
    // pieces 0 to 2 may be collapsed, the first not yet collapsed first.
    var t: KeptTable = .{ .len = 64 * mib, .filled = 9 * mib - page, .written = 8 * mib, .used = true };
    var plan = planTable(t, .{ .lead = page }, keep_fill_most, 1, page);
    try std.testing.expectEqual(9 * mib, plan.next.written);
    try std.testing.expectEqual(@as(?usize, 0), plan.collapse);
    t = plan.next;
    t.collapsed = 2;
    try std.testing.expectEqual(@as(?usize, 2), planTable(t, .{ .lead = 0 }, keep_fill_most, 2, page).collapse);
    t.collapsed = 3;
    try std.testing.expectEqual(@as(?usize, null), planTable(t, .{ .lead = 0 }, keep_fill_most, 2, page).collapse);
    // At 10 MiB, exactly the start of piece 5, piece 4 is the lag piece.
    t.filled = 10 * mib - page;
    plan = planTable(t, .{ .lead = page }, keep_fill_most, 3, page);
    try std.testing.expectEqual(@as(?usize, 3), plan.collapse);
    // A Table written whole never has its last piece collapsed.
    const full: KeptTable = .{ .len = 6 * mib, .filled = 6 * mib - page, .written = 5 * mib, .collapsed = 2, .used = true };
    plan = planTable(full, .{ .lead = page }, keep_fill_most, 1, page);
    try std.testing.expectEqual(@as(?usize, null), plan.collapse);
    try std.testing.expectEqual(plan.fill_from, plan.fill_to);
    // The step, with the program at its tripwire, a page past where the
    // keeper last saw it a turn ago.
    for ([_]usize{ 4 << 10, 64 << 10, 256 << 10, 1 * mib, 2 * mib, 8 * mib, 100 * mib }) |w| {
        const at: KeptTable = .{ .len = 1 << 30, .filled = w - page, .written = w - page, .used = true };
        const p = planTable(at, .{ .lead = page }, keep_fill_most, 1, page);
        const step = p.fill_to - p.fill_from;
        if (w < huge_page) {
            // In the first piece, nothing below 64 KiB written, then at
            // most 32 KiB at this rate.
            try std.testing.expectEqual(firstStep(w, page, page), step);
            try std.testing.expect(step <= first_step_most);
            try std.testing.expectEqual(w < first_fill_from, step == 0);
            continue;
        }
        try std.testing.expectEqual(w, p.fill_from);
        try std.testing.expect(step <= @max(w / 8, keep_step_least));
        try std.testing.expect(step <= keep_step_most);
        try std.testing.expect(step >= @min(w / 8, keep_step_most) -| page);
        try std.testing.expectEqual(p.fill_to, p.next.filled);
        try std.testing.expectEqual(@as(u8, 0), p.next.boost);
    }
    // Written well past its tripwire, the program outran the keeper: the
    // step doubles, up to a piece.
    var fast: KeptTable = .{ .len = 1 << 30, .filled = 64 * mib, .used = true };
    for (0..5) |turn| {
        const p = planTable(fast, .{ .lead = 64 * page }, keep_fill_most, turn, page);
        try std.testing.expect(p.fill_to - p.fill_from <= huge_page);
        fast = p.next;
    }
    try std.testing.expectEqual(@as(u8, keep_boost_most), fast.boost);
    try std.testing.expectEqual(huge_page, stepFor(fast.written, fast.boost, page));
    // No more than the turn has left, and nothing past the Table's end.
    plan = planTable(fast, .{ .lead = page }, 3 * page, 9, page);
    try std.testing.expectEqual(3 * page, plan.fill_to - plan.fill_from);
    const near: KeptTable = .{ .len = 64 * mib, .filled = 64 * mib - 2 * page, .used = true };
    plan = planTable(near, .{ .lead = page }, keep_fill_most, 1, page);
    try std.testing.expectEqual(64 * mib, plan.fill_to);
    // Resident pages past a gap, or past what was looked at: the run is
    // the frontier, and nothing is filled.
    plan = planTable(.{ .len = 64 * mib, .used = true }, .{ .lead = 4 * page, .past = true }, keep_fill_most, 1, page);
    try std.testing.expectEqual(4 * page, plan.next.written);
    try std.testing.expectEqual(4 * page, plan.next.filled);
    try std.testing.expectEqual(plan.fill_from, plan.fill_to);
}

test "the keeper fills a Table ahead by at least twice what it was written by a turn since its last look, up to 2 MiB, and in its first piece by that once, up to 64 KiB" {
    const page: usize = 4096;
    const mib: usize = 1 << 20;
    // 600 KiB written in the 3 turns since the keeper last saw it move.
    const t: KeptTable = .{ .len = 1 << 30, .filled = 3 * mib, .written = 3 * mib - 600 * 1024 + page, .seen = 7, .used = true };
    const p = planTable(t, .{ .lead = page }, keep_fill_most, 10, page);
    try std.testing.expectEqual(@as(u64, 10), p.next.seen);
    try std.testing.expect(p.fill_to - p.fill_from >= 400 * 1024);
    try std.testing.expect(p.fill_to - p.fill_from <= huge_page);
    // In the first piece, the rate once, at most 64 KiB.
    const first: KeptTable = .{ .len = 1 << 30, .filled = 1 * mib, .written = 1 * mib - 600 * 1024 + page, .seen = 7, .used = true };
    const q = planTable(first, .{ .lead = page }, keep_fill_most, 10, page);
    try std.testing.expectEqual(2 * first_step_most, q.fill_to - q.fill_from);
    const fast: KeptTable = .{ .len = 1 << 30, .filled = 64 * mib, .written = 32 * mib, .seen = 9, .used = true };
    try std.testing.expectEqual(huge_page, planTable(fast, .{ .lead = page }, keep_fill_most, 10, page).fill_to - (64 * mib + page));
}

test "the keeper takes the pieces a grow faulted in huge as collapsed, with no collapse" {
    const mib: usize = 1 << 20;
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    tables_lock.lock();
    keeper.tables[0].grown_from = 1;
    keeper.tables[0].grown_to = 3;
    keeper.tables[0].advised = true;
    tables_lock.unlock();
    f.write(0, 11 * mib);
    _ = keepTurnsForTest(1 << 40, 8);
    try std.testing.expectEqualSlices(usize, &.{ 0, 3 }, f.collapsed_at[0..f.collapses]);
    const t = keptForTest(f.base).?;
    try std.testing.expectEqual(@as(usize, 4), t.collapsed);
    try std.testing.expect(t.advised);
    try std.testing.expectEqual(Forgot.forgotten_advised, forgetForTest(f.base));
}

test "the keeper looks at a Table whose tripwire is untouched in 2, 4, then every 8 turns, and every turn once it moves or has a piece to collapse" {
    const page: usize = 4096;
    var t: KeptTable = .{ .len = 64 << 20, .filled = 8 * page, .written = 4 * page, .used = true };
    var turn: u64 = 10;
    for ([_]u64{ 2, 4, 8, 8 }) |wait| {
        const p = planTable(t, .{ .lead = 0 }, keep_fill_most, turn, page);
        try std.testing.expectEqual(turn + wait, p.next.due);
        try std.testing.expectEqual(t.filled, p.next.filled);
        t = p.next;
        turn = t.due;
    }
    var p = planTable(t, .{ .lead = page }, keep_fill_most, turn, page);
    try std.testing.expectEqual(turn + 1, p.next.due);
    try std.testing.expectEqual(@as(u8, 0), p.next.idle);
    // Idle with a piece left to collapse: due next turn.
    t = .{ .len = 64 << 20, .filled = 8 << 20, .written = 8 << 20, .idle = 5, .used = true };
    p = planTable(t, .{ .lead = 0 }, keep_fill_most, turn, page);
    try std.testing.expectEqual(@as(?usize, 0), p.collapse);
    try std.testing.expectEqual(turn + 1, p.next.due);
}

/// Test only: that the pieces of `t` from its `collapsed` on, below 64,
/// that need no collapse but for a `grow`'s, are those of `pieces` (a bit
/// each); the keeper forgets those below `collapsed`.
fn expectAheadForTest(t: KeptTable, pieces: u64) !void {
    var mask: u64 = 0;
    for (0..64) |piece| if (t.madeHuge(piece) and !(piece >= t.grown_from and piece < t.grown_to)) {
        mask |= @as(u64, 1) << @intCast(piece);
    };
    const below: u64 = if (t.collapsed >= 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(t.collapsed)) - 1;
    try std.testing.expectEqual(pieces & ~below, mask);
}

/// Test only: an address no mapping holds, for a kept Table of
/// `FakePages`, which the keeper reaches only through its fakes.
const fake_base: usize = 1 << 44;

/// Test only: keep a Table of `len` bytes on fake pages (`FakePages`),
/// with free 2 MiB blocks to spare, from turn 0 of a clean keeper.
fn fakeKeeperForTest(f: *FakePages, len: usize) !void {
    keep_fake_for_test = f;
    keeper.* = .{};
    try std.testing.expect(keepForTest(f.base, len));
}

fn endFakeKeeperForTest(f: *FakePages) void {
    _ = forgetForTest(f.base);
    keep_fake_for_test = null;
    collapse_hook_for_test = null;
    keeper.* = .{};
}

test "a kept Table written 9 MiB, its keeper turning as it grows, has pieces 0 to 2 collapsed and holds no more than a step past what it wrote" {
    const mib: usize = 1 << 20;
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    var now: i96 = 1 << 40;
    var written: usize = 0;
    while (written < 9 * mib) : (written += 256 << 10) {
        f.write(written, written + (256 << 10));
        now = keepTurnsForTest(now, 1);
    }
    try std.testing.expect(f.filled > 0);
    now = keepTurnsForTest(now, 8);
    const t = keptForTest(f.base).?;
    try std.testing.expectEqual(@as(usize, 3), f.collapses);
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, f.collapsed_at[0..3]);
    try std.testing.expectEqual(@as(usize, 3), t.collapsed);
    try std.testing.expect(t.written <= 9 * mib);
    try std.testing.expect(t.filled <= 9 * mib + huge_page);
    var resident: usize = 0;
    for (f.resident) |r| resident += @intFromBool(r);
    try std.testing.expect(resident * std.heap.pageSize() <= 9 * mib + huge_page);
    // Written to its end, every piece but its last is collapsed.
    f.write(9 * mib, 16 * mib);
    _ = keepTurnsForTest(now, 16);
    try std.testing.expectEqual(@as(usize, 7), f.collapses);
    try std.testing.expectEqual(@as(usize, 7), keptForTest(f.base).?.collapsed);
}

test "a kept Table written 9 MiB has pieces 1 to 4 made huge ahead as it nears each, and only piece 0 collapsed; one that falls back backs off and is collapsed" {
    const mib: usize = 1 << 20;
    aheads_for_test = true;
    defer aheads_for_test = false;
    for ([_]bool{ false, true }) |small| {
        var f: FakePages = .{ .base = fake_base, .ahead_small = small };
        try fakeKeeperForTest(&f, 16 * mib);
        defer endFakeKeeperForTest(&f);
        var now: i96 = 1 << 40;
        var written: usize = 0;
        while (written < 9 * mib) : (written += 256 << 10) {
            f.write(written, written + (256 << 10));
            now = keepTurnsForTest(now, 1);
        }
        now = keepTurnsForTest(now, 8);
        const t = keptForTest(f.base).?;
        if (!small) {
            try std.testing.expectEqual(@as(usize, 4), f.aheads);
            try expectAheadForTest(t, 0b11110);
            try std.testing.expectEqual(@as(usize, 1), f.collapses);
            try std.testing.expectEqual(@as(usize, 0), f.collapsed_at[0]);
            try std.testing.expectEqual(10 * mib, t.filled);
        } else {
            try std.testing.expect(f.aheads >= 1);
            try expectAheadForTest(t, 0);
            try std.testing.expect(f.collapses >= 2);
            try std.testing.expect(keeper.ahead_backoff > ahead_backoff_least);
        }
    }
}

test "the keeper never collapses a kept Table's first piece, and a Table whose later pieces are all made huge ahead is never collapsed, so its mapping is never split" {
    const mib: usize = 1 << 20;
    piece0_small_for_test = true;
    defer piece0_small_for_test = false;
    defer aheads_for_test = false;
    // Collapses alone, the fallback: pieces 1 and 2, not 0, and the
    // Table split before the first.
    for ([_]bool{ false, true }) |aheads| {
        aheads_for_test = aheads;
        var f: FakePages = .{ .base = fake_base };
        try fakeKeeperForTest(&f, 16 * mib);
        defer endFakeKeeperForTest(&f);
        var now: i96 = 1 << 40;
        var written: usize = 0;
        while (written < 9 * mib) : (written += 256 << 10) {
            f.write(written, written + (256 << 10));
            now = keepTurnsForTest(now, 1);
        }
        now = keepTurnsForTest(now, 8);
        const t = keptForTest(f.base).?;
        // Pieces 0 and 1 are behind the lag piece as far as the keeper
        // has seen (to 7.5 MiB, with pieces made huge ahead).
        try std.testing.expect(t.collapsed >= 2);
        if (aheads) {
            try expectAheadForTest(t, 0b11110);
            try std.testing.expectEqual(@as(usize, 0), f.collapses);
            try std.testing.expect(!t.split);
        } else {
            try std.testing.expectEqualSlices(usize, &.{ 1, 2 }, f.collapsed_at[0..f.collapses]);
            try expectAheadForTest(t, 0);
            try std.testing.expect(t.split);
        }
    }
}

test "the keeper splits a kept Table's mapping just before its first collapse, once, and not a Table it never collapses" {
    const mib: usize = 1 << 20;
    var f: FakePages = .{ .base = fake_base, .blocks = 8 };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    f.write(0, 9 * mib);
    // A reading at the floor: no collapse, so no split.
    var now = keepTurnsForTest(1 << 40, 4);
    try std.testing.expectEqual(@as(usize, 0), f.collapses);
    try std.testing.expect(!keptForTest(f.base).?.split);
    f.blocks = 64;
    now = keepTurnsForTest(now, 1);
    try std.testing.expectEqual(@as(usize, 1), f.collapses);
    try std.testing.expect(keptForTest(f.base).?.split);
    _ = keepTurnsForTest(now, 4);
    try std.testing.expectEqual(@as(usize, 3), f.collapses);
    try std.testing.expect(keptForTest(f.base).?.split);
}

test "the keeper stops a fill at the start of the next piece while the frontier is more than 512 KiB from it, has the piece ask for huge pages once the program writes 512 KiB before it, and faults it in huge at 32 KiB before it, unless the program faulted it in first" {
    const mib: usize = 1 << 20;
    const kib: usize = 1 << 10;
    aheads_for_test = true;
    defer aheads_for_test = false;
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    // 3 MiB in a turn: the step reaches past 4 MiB, so the fill stops there.
    f.write(0, 3 * mib);
    var now = keepTurnsForTest(1 << 40, 1);
    var t = keptForTest(f.base).?;
    try std.testing.expectEqual(4 * mib, t.filled);
    try std.testing.expect(t.pending);
    try std.testing.expectEqual(@as(usize, 0), t.hint);
    // Nothing written at 3.5 MiB: piece 2 does not ask.
    now = keepTurnsForTest(now, 2);
    t = keptForTest(f.base).?;
    try std.testing.expectEqual(@as(u64, 0), keeper.stats.hints);
    try std.testing.expectEqual(@as(usize, 0), t.hint);
    // Written at 3.5 MiB, in pages already filled: piece 2 asks for huge
    // pages, and nothing is faulted in.
    f.write(3 * mib, 3 * mib + 512 * kib + 64);
    now = keepTurnsForTest(now, 2);
    t = keptForTest(f.base).?;
    try std.testing.expectEqual(@as(u64, 1), keeper.stats.hints);
    try std.testing.expectEqual(4 * mib, t.hint);
    try expectAheadForTest(t, 0b100);
    try std.testing.expectEqual(@as(usize, 0), f.aheads);
    try std.testing.expectEqual(4 * mib, t.filled);
    // Written up to 64 KiB before it: still only asking.
    f.write(3 * mib + 512 * kib, 4 * mib - 64 * kib + 64);
    now = keepTurnsForTest(now, 2);
    try std.testing.expectEqual(@as(usize, 0), f.aheads);
    try std.testing.expectEqual(4 * mib, keptForTest(f.base).?.filled);
    // Written 32 KiB before it: piece 2 is faulted in huge.
    f.write(4 * mib - 64 * kib, 4 * mib - 32 * kib + 64);
    now = keepTurnsForTest(now, 2);
    t = keptForTest(f.base).?;
    try std.testing.expectEqual(@as(usize, 1), f.aheads);
    try expectAheadForTest(t, 0b100);
    try std.testing.expectEqual(6 * mib, t.filled);
    try std.testing.expectEqual(@as(usize, 0), t.hint);
    try std.testing.expect(t.pending);
    // Three quarters into piece 2: piece 3 asks.
    f.write(4 * mib - 32 * kib, 5 * mib + 512 * kib + 64);
    now = keepTurnsForTest(now, 2);
    t = keptForTest(f.base).?;
    try std.testing.expectEqual(6 * mib, t.hint);
    try expectAheadForTest(t, 0b1100);
    try std.testing.expectEqual(@as(usize, 1), f.aheads);
    // The program reaches piece 3 first and faults it in whole: the
    // keeper faults in nothing, takes its frontier as inside the piece,
    // and has piece 4 ask three quarters into it (piece 3, asking, is
    // looked at every other turn).
    f.write(5 * mib + 512 * kib, 8 * mib);
    _ = keepTurnsForTest(now, 3);
    t = keptForTest(f.base).?;
    try std.testing.expectEqual(@as(usize, 1), f.aheads);
    try std.testing.expectEqual(8 * mib, t.filled);
    try std.testing.expectEqual(8 * mib, t.hint);
    try expectAheadForTest(t, 0b11100);
    try std.testing.expectEqual(@as(u64, 3), keeper.stats.hints);
    try std.testing.expectEqual(@as(u64, 1), keeper.stats.reached);
    try std.testing.expectEqual(@as(u64, 0), keeper.stats.late);
}

test "a piece made huge ahead that falls back closes huge-ahead for a back-off of 4 ms, doubling with each fall-back up to 1 s, and a success opens it at 4 ms again" {
    var f: FakePages = .{ .base = fake_base, .ahead_small = true };
    try fakeKeeperForTest(&f, 16 << 20);
    defer endFakeKeeperForTest(&f);
    const now: i96 = 1 << 40;
    try std.testing.expect(aheadOpen(now));
    var want: i96 = ahead_backoff_least;
    for (0..12) |_| {
        try std.testing.expectEqual(Ahead.small, hugeAhead(fake_base + huge_page, now, false));
        try std.testing.expectEqual(now + want, keeper.ahead_after);
        try std.testing.expect(!aheadOpen(now + want - 1));
        try std.testing.expect(aheadOpen(now + want));
        want = @min(2 * want, ahead_backoff_most);
    }
    try std.testing.expectEqual(ahead_backoff_most, keeper.ahead_backoff);
    f.ahead_small = false;
    try std.testing.expectEqual(Ahead.huge, hugeAhead(fake_base + huge_page, now + ahead_backoff_most, false));
    try std.testing.expectEqual(ahead_backoff_least, keeper.ahead_backoff);
    try std.testing.expectEqual(@as(u64, 12), keeper.stats.ahead_small);
    try std.testing.expectEqual(@as(u64, 1), keeper.stats.ahead_huge);
    // A reading at the floor closes it too.
    f.blocks = 8;
    try std.testing.expect(!aheadOpen(now + 2 * ahead_backoff_most));
}

test "while a reading has 8 free 2 MiB blocks or fewer the keeper makes no piece huge ahead and fills small, and once blocks are free it makes the next huge and collapses those filled small" {
    const mib: usize = 1 << 20;
    aheads_for_test = true;
    defer aheads_for_test = false;
    var f: FakePages = .{ .base = fake_base, .blocks = 8 };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    var now: i96 = 1 << 40;
    var written: usize = 0;
    while (written < 6 * mib) : (written += 256 << 10) {
        f.write(written, written + (256 << 10));
        now = keepTurnsForTest(now, 1);
    }
    try std.testing.expectEqual(@as(usize, 0), f.aheads);
    try std.testing.expectEqual(@as(usize, 0), f.collapses);
    try std.testing.expect(f.filled > 0);
    try expectAheadForTest(keptForTest(f.base).?, 0);
    f.blocks = 64;
    while (written < 12 * mib) : (written += 256 << 10) {
        f.write(written, written + (256 << 10));
        now = keepTurnsForTest(now, 1);
    }
    _ = keepTurnsForTest(now, 8);
    const t = keptForTest(f.base).?;
    try std.testing.expect(f.aheads >= 1);
    // Pieces 0 to 2, filled small while blocks were short, are collapsed.
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, f.collapsed_at[0..3]);
    for (0..3) |piece| try std.testing.expect(!t.madeHuge(piece));
}

test "the keeper collapses nothing while a reading has 8 free 2 MiB blocks or fewer, then one piece a turn, none within 2 ms of the last" {
    const mib: usize = 1 << 20;
    var f: FakePages = .{ .base = fake_base, .blocks = 8 };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    f.write(0, 9 * mib);
    var now = keepTurnsForTest(1 << 40, 8);
    try std.testing.expectEqual(@as(usize, 0), f.collapses);
    try std.testing.expectEqual(@as(usize, 0), keptForTest(f.base).?.collapsed);
    f.blocks = 9;
    now += collapse_gap_ns;
    keepTurn(now);
    try std.testing.expectEqual(@as(usize, 1), f.collapses);
    keepTurn(now + keep_period_ns);
    try std.testing.expectEqual(@as(usize, 1), f.collapses);
    now += collapse_gap_ns;
    keepTurn(now);
    try std.testing.expectEqual(@as(usize, 2), f.collapses);
    now = keepTurnsForTest(now, 8);
    try std.testing.expectEqual(@as(usize, 3), f.collapses);
    // On Linux the reading itself, from /proc/buddyinfo: at the floor,
    // none. The Table, untouched since its pieces were collapsed, is
    // looked at once in up to 8 turns; a piece held back by the reading
    // lets it back off as well, and it is collapsed at the first turn
    // with blocks for it.
    const linux = builtin.os.tag == .linux;
    defer if (linux) useBuddyinfoForTest(null);
    if (linux) {
        f.blocks = null;
        useBuddyinfoForTest(buddyinfo_fragmented);
    } else f.blocks = 8;
    f.write(9 * mib, 12 * mib);
    now = keepTurnsForTest(now, 1 << keep_idle_most);
    try std.testing.expectEqual(12 * mib, keptForTest(f.base).?.written);
    try std.testing.expectEqual(@as(usize, 3), f.collapses);
    now = keepTurnsForTest(now, 8);
    try std.testing.expectEqual(@as(usize, 3), f.collapses);
    if (linux) useBuddyinfoForTest(buddyinfo_plenty) else f.blocks = 64;
    now += collapse_gap_ns;
    keepTurn(now);
    try std.testing.expectEqual(@as(usize, 4), f.collapses);
    _ = keepTurnsForTest(now, 1);
    try std.testing.expectEqual(@as(usize, 5), f.collapses);
}

test "the keeper fills nothing ahead of a Table written out of order, follows it past its gaps, and leaves small a piece it did not write whole" {
    const mib: usize = 1 << 20;
    const page = std.heap.pageSize();
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    // A run, a gap, and a page past it: the frontier is past that page.
    f.write(0, 64 << 10);
    f.write(1 * mib, 1 * mib + page);
    var now = keepTurnsForTest(1 << 40, 1);
    try std.testing.expectEqual(@as(usize, 0), f.filled);
    try std.testing.expectEqual(1 * mib + page, keptForTest(f.base).?.written);
    // Written to 9 MiB but for one page of piece 0: piece 0 stays small,
    // and pieces 1 and 2 are collapsed.
    for (0..8) |_| {
        f.write(0, 9 * mib);
        f.resident[(1 * mib - page) / page] = false;
        now = keepTurnsForTest(now, 1);
    }
    try std.testing.expectEqualSlices(usize, &.{ 1, 2 }, f.collapsed_at[0..f.collapses]);
    try std.testing.expectEqual(@as(usize, 3), keptForTest(f.base).?.collapsed);
}

/// Test only: keep the segment at `at`, as a heap does as it maps one
/// (`keepSegmentSlot`, `keepSegment`).
fn keepSegmentForTest(at: usize) !void {
    for (kept_segments) |*e| {
        // Uncounted: a slot, as `keepSegmentSlot` takes one.
        if (e.at.cmpxchgStrong(0, 1, .acquire, .monotonic) == null) {
            e.at.store(at, .release);
            return;
        }
    }
    return error.NoSlot;
}

/// Test only: whether the segment at `at` is kept.
fn segmentKeptForTest(at: usize) bool {
    for (kept_segments) |*e| if (e.at.load(.acquire) == at) return true;
    return false;
}

fn endKeptSegmentsForTest() void {
    for (kept_segments) |*e| e.* = .{};
    segments_refused.store(false, .monotonic);
}

test "the keeper faults a kept segment's pages in two pages past what its heap has handed out, at most 1 MiB a turn, and makes each piece huge 4 turns after its heap fills it, then forgets the segment" {
    const mib: usize = 1 << 20;
    var f: FakePages = .{ .base = fake_base, .segment_used = 2 };
    keep_fake_for_test = &f;
    keeper.* = .{};
    defer endFakeKeeperForTest(&f);
    defer endKeptSegmentsForTest();
    try keepSegmentForTest(f.base);
    var now = keepTurnsForTest(1 << 40, 1);
    try std.testing.expectEqual(4 * page_size, f.filled);
    // 18 pages handed out in a turn: 1 MiB of them faulted in, the rest
    // the next turn.
    f.segment_used = 20;
    now = keepTurnsForTest(now, 1);
    try std.testing.expectEqual(4 * page_size + mib, f.filled);
    now = keepTurnsForTest(now, 1);
    try std.testing.expectEqual(22 * page_size, f.filled);
    // Piece 0 full: made huge 4 turns on, and nothing past 2 pages more.
    f.segment_used = 32;
    now = keepTurnsForTest(now, 4);
    try std.testing.expectEqual(@as(usize, 0), f.collapses);
    now = keepTurnsForTest(now, 1);
    try std.testing.expectEqualSlices(usize, &.{0}, f.collapsed_at[0..f.collapses]);
    try std.testing.expectEqual(34 * page_size, f.filled);
    try std.testing.expect(segmentKeptForTest(f.base));
    // Piece 1 full: made huge, and the segment forgotten.
    f.segment_used = 64;
    now = keepTurnsForTest(now, 8);
    try std.testing.expectEqualSlices(usize, &.{ 0, 1 }, f.collapsed_at[0..f.collapses]);
    try std.testing.expectEqual(segment_size, f.filled);
    try std.testing.expect(!segmentKeptForTest(f.base));
    try std.testing.expectEqual(@as(u64, 2), keeper.stats.seg_huge);
    _ = keepTurnsForTest(now, 4);
    try std.testing.expectEqual(@as(usize, 2), f.collapses);
}

test "the keeper makes a kept segment's piece huge only in a turn that may collapse, while a reading has free blocks, and a refusal leaves it small and keeps no more segments" {
    var f: FakePages = .{ .base = fake_base, .segment_used = 40, .blocks = 8 };
    keep_fake_for_test = &f;
    keeper.* = .{};
    defer endFakeKeeperForTest(&f);
    defer endKeptSegmentsForTest();
    try keepSegmentForTest(f.base);
    // A reading at the floor: nothing.
    var now = keepTurnsForTest(1 << 40, 8);
    try std.testing.expectEqual(@as(usize, 0), f.collapses);
    // Within 2 ms of the last collapse: nothing.
    f.blocks = 64;
    keeper.last_collapse = now + keep_period_ns;
    keepTurn(now + keep_period_ns);
    try std.testing.expectEqual(@as(usize, 0), f.collapses);
    now = keepTurnsForTest(now + keep_period_ns, 1);
    try std.testing.expectEqual(@as(usize, 1), f.collapses);
    // Refused: piece 1 stays small, and no new segment is kept.
    f.refuse = true;
    f.segment_used = 64;
    _ = keepTurnsForTest(now, 8);
    try std.testing.expectEqual(@as(u64, 1), keeper.stats.seg_refused);
    try std.testing.expectEqual(@as(u64, 1), keeper.stats.seg_small);
    try std.testing.expect(!segmentKeptForTest(f.base));
    try std.testing.expect(segments_refused.load(.monotonic));
    try std.testing.expectEqual(@as(?usize, null), keepSegmentSlot());
}

test "on Linux the keeper makes a kept segment's first piece one huge page once its heap has handed out its pages, keeps its bytes, and leaves its second small while it fills" {
    if (!keeperRunsHereForTest()) return error.SkipZigTest;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    keeper.* = .{};
    defer keeper.* = .{};
    defer endKeptSegmentsForTest();
    const raw = try std.posix.mmap(null, 2 * segment_size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer std.posix.munmap(raw);
    const at = std.mem.alignForward(usize, @intFromPtr(raw.ptr), segment_size);
    const seg: *Segment = @ptrFromInt(at);
    seg.* = .{ .heap = undefined, .used = 2, .kept = true };
    try keepSegmentForTest(at);
    const bytes: [*]u8 = @ptrFromInt(at);
    var now: i96 = 1 << 40;
    // The heap hands out its pages and writes them, a turn every page.
    var page: usize = 2;
    while (page < 40) : (page += 1) {
        @atomicStore(usize, &seg.used, page + 1, .monotonic);
        for (bytes[page * page_size ..][0..page_size], 0..) |*b, j| b.* = keptByteForTest(page * page_size + j, 3);
        now = keepTurnsForTest(now, 1);
    }
    now = keepTurnsForTest(now, 8);
    try std.testing.expectEqual(@as(u64, 1), keeper.stats.seg_huge);
    try std.testing.expectEqual(huge_page, (try mappingForTest(at)).huge);
    try std.testing.expectEqual(@as(usize, 0), (try mappingForTest(at + huge_page)).huge);
    try std.testing.expect(try residentForTest(bytes + huge_page, huge_page) <= (40 + heap_ahead_pages - pages_per_piece) * page_size);
    var page2: usize = 2;
    while (page2 < 40) : (page2 += 1) {
        for (bytes[page2 * page_size ..][0..page_size], 0..) |b, j| try std.testing.expectEqual(keptByteForTest(page2 * page_size + j, 3), b);
    }
}

var dropped_for_test: Forgot = .not_kept;

fn dropFakeForTest() void {
    dropped_for_test = forgetForTest(fake_base);
}

test "a kept Table dropped while the keeper collapses its piece is given back by the keeper once the collapse returns, and one dropped between turns is forgotten" {
    const mib: usize = 1 << 20;
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    f.write(0, 6 * mib);
    collapse_hook_for_test = dropFakeForTest;
    var now = keepTurnsForTest(1 << 40, 1);
    try std.testing.expectEqual(Forgot.keeper_gives_back, dropped_for_test);
    try std.testing.expectEqual(@as(usize, 1), f.collapses);
    try std.testing.expectEqual(@as(?usize, fake_base), f.given_back);
    try std.testing.expectEqual(@as(?KeptTable, null), keptForTest(f.base));
    try std.testing.expectEqual(@as(usize, 0), keeper.high);
    // Forgotten: no more turns touch it.
    now = keepTurnsForTest(now, 4);
    try std.testing.expectEqual(@as(usize, 1), f.collapses);
    collapse_hook_for_test = null;
    f.given_back = null;
    try std.testing.expect(keepForTest(f.base, 16 * mib));
    try std.testing.expectEqual(Forgot.forgotten, forgetForTest(f.base));
    try std.testing.expectEqual(Forgot.not_kept, forgetForTest(f.base));
    _ = keepTurnsForTest(now, 4);
    try std.testing.expectEqual(@as(?usize, null), f.given_back);
}

test "a kept Table dropped while the keeper has a piece of it ask for huge pages, or makes one huge ahead, is given back by the keeper mapped afresh" {
    const mib: usize = 1 << 20;
    aheads_for_test = true;
    defer aheads_for_test = false;
    defer ahead_hook_for_test = null;
    // Dropped as its piece 2 asks (`hintAhead`), the Table's first advice.
    {
        var f: FakePages = .{ .base = fake_base };
        try fakeKeeperForTest(&f, 16 * mib);
        defer endFakeKeeperForTest(&f);
        f.write(0, 3 * mib);
        var now = keepTurnsForTest(1 << 40, 1);
        try std.testing.expect(!keptForTest(f.base).?.advised);
        f.write(3 * mib, 3 * mib + 512 * 1024 + 64);
        ahead_hook_for_test = dropFakeForTest;
        now = keepTurnsForTest(now, 2);
        try std.testing.expectEqual(Forgot.keeper_gives_back, dropped_for_test);
        try std.testing.expectEqual(@as(u64, 1), keeper.stats.hints);
        try std.testing.expectEqual(@as(?usize, fake_base), f.given_back);
        try std.testing.expect(f.given_back_advised);
        try std.testing.expectEqual(@as(?KeptTable, null), keptForTest(f.base));
        try std.testing.expectEqual(@as(usize, 0), keeper.high);
        ahead_hook_for_test = null;
        dropped_for_test = .not_kept;
    }
    // Dropped as its piece 1 is made huge ahead (`hugeAhead`), at once,
    // the frontier landing within 32 KiB of it.
    {
        var f: FakePages = .{ .base = fake_base };
        try fakeKeeperForTest(&f, 16 * mib);
        defer endFakeKeeperForTest(&f);
        f.write(0, 2 * mib - 16 * 1024);
        ahead_hook_for_test = dropFakeForTest;
        _ = keepTurnsForTest(1 << 40, 1);
        try std.testing.expectEqual(Forgot.keeper_gives_back, dropped_for_test);
        try std.testing.expectEqual(@as(usize, 1), f.aheads);
        try std.testing.expectEqual(@as(?usize, fake_base), f.given_back);
        try std.testing.expect(f.given_back_advised);
        try std.testing.expectEqual(@as(usize, 0), keeper.high);
        dropped_for_test = .not_kept;
    }
}

test "the keeper collapses no more once Linux refuses a collapse, passes over every piece it would have collapsed, keeps filling ahead, and looks at a Table untouched since in 2, 4, then every 8 turns" {
    const mib: usize = 1 << 20;
    var f: FakePages = .{ .base = fake_base, .refuse = true };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    f.write(0, 6 * mib);
    var now = keepTurnsForTest(1 << 40, 4);
    try std.testing.expect(keeper.collapse_refused);
    try std.testing.expectEqual(@as(u64, 1), keeper.stats.collapses);
    // Written to 6 MiB: pieces 0 and 1 lie behind the lag piece.
    try std.testing.expectEqual(@as(usize, 2), keptForTest(f.base).?.collapsed);
    try std.testing.expect(f.filled > 0);
    const looks = keeper.stats.looks;
    now = keepTurnsForTest(now, 32);
    try std.testing.expect(keeper.stats.looks - looks <= 6);
    // Written on, it is filled ahead, and nothing is collapsed.
    f.write(6 * mib, 12 * mib);
    _ = keepTurnsForTest(now, 16);
    try std.testing.expectEqual(@as(u64, 1), keeper.stats.collapses);
    try std.testing.expectEqual(@as(usize, 5), keptForTest(f.base).?.collapsed);
}

test "a Table that stops growing while the keeper reads before its end for the program's writes is looked at in 2, then every 4 turns, and every other turn once its next piece asks" {
    const mib: usize = 1 << 20;
    const kib: usize = 1 << 10;
    aheads_for_test = true;
    defer aheads_for_test = false;
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    // 3 MiB in a turn: the fill stops at 4 MiB, and the keeper reads
    // 512 KiB before it.
    f.write(0, 3 * mib);
    var now = keepTurnsForTest(1 << 40, 1);
    try std.testing.expect(keptForTest(f.base).?.pending);
    var looks = keeper.stats.looks;
    now = keepTurnsForTest(now, 32);
    try std.testing.expectEqual(@as(u64, 9), keeper.stats.looks - looks);
    // Written at 3.5 MiB: piece 2 asks within 4 turns, and the keeper
    // reads 32 KiB before it every other turn.
    f.write(3 * mib, 3 * mib + 512 * kib + 64);
    now = keepTurnsForTest(now, 4);
    try std.testing.expectEqual(4 * mib, keptForTest(f.base).?.hint);
    looks = keeper.stats.looks;
    now = keepTurnsForTest(now, 32);
    try std.testing.expectEqual(@as(u64, 16), keeper.stats.looks - looks);
    try std.testing.expectEqual(@as(usize, 0), f.aheads);
    // Written 32 KiB before it: faulted in within two turns.
    f.write(3 * mib + 512 * kib, 4 * mib - 32 * kib + 64);
    _ = keepTurnsForTest(now, 2);
    try std.testing.expectEqual(@as(usize, 1), f.aheads);
}

test "a Table written to its end, its last piece made huge ahead, is looked at in 2, 4, then every 8 turns" {
    const mib: usize = 1 << 20;
    aheads_for_test = true;
    defer aheads_for_test = false;
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 6 * mib);
    defer endFakeKeeperForTest(&f);
    var now: i96 = 1 << 40;
    var written: usize = 0;
    while (written < 6 * mib) : (written += 128 << 10) {
        f.write(written, written + (128 << 10));
        now = keepTurnsForTest(now, 1);
    }
    try std.testing.expectEqual(@as(usize, 2), f.aheads);
    now = keepTurnsForTest(now, 8);
    const looks = keeper.stats.looks;
    _ = keepTurnsForTest(now, 32);
    try std.testing.expect(keeper.stats.looks - looks <= 6);
}

test "a Table whose read before its next piece finds the program's writes while no piece may be made huge ahead backs off as one whose read finds none" {
    const mib: usize = 1 << 20;
    const kib: usize = 1 << 10;
    aheads_for_test = true;
    defer aheads_for_test = false;
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    f.write(0, 3 * mib);
    var now = keepTurnsForTest(1 << 40, 1);
    try std.testing.expect(keptForTest(f.base).?.pending);
    // Written past the read, with a reading at the floor.
    f.write(3 * mib, 3 * mib + 512 * kib + 64);
    f.blocks = 8;
    const looks = keeper.stats.looks;
    now = keepTurnsForTest(now, 32);
    try std.testing.expect(keeper.stats.looks - looks <= 9);
    try std.testing.expectEqual(@as(usize, 0), keptForTest(f.base).?.hint);
    // Blocks again: the piece asks within 4 turns.
    f.blocks = 64;
    _ = keepTurnsForTest(now, 4);
    try std.testing.expectEqual(4 * mib, keptForTest(f.base).?.hint);
}

test "while a reading has no free blocks for a collapse, a Table with pieces to collapse backs off as an idle one, and is collapsed at the first turn with blocks" {
    const mib: usize = 1 << 20;
    var f: FakePages = .{ .base = fake_base, .blocks = 8 };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    f.write(0, 9 * mib);
    var now = keepTurnsForTest(1 << 40, 1);
    const looks = keeper.stats.looks;
    now = keepTurnsForTest(now, 32);
    try std.testing.expect(keeper.stats.looks - looks <= 6);
    try std.testing.expectEqual(@as(usize, 0), f.collapses);
    f.blocks = 64;
    _ = keepTurnsForTest(now, 1);
    try std.testing.expectEqual(@as(usize, 1), f.collapses);
}

test "the keeper passes over at once the pieces that need no collapse, the first and those a grow faulted in huge, in a turn that may not collapse, and stops at the first that does" {
    const mib: usize = 1 << 20;
    piece0_small_for_test = true;
    defer piece0_small_for_test = false;
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    markGrown(f.base, 1, 4);
    f.write(0, 13 * mib);
    // Within 2 ms of the last collapse: no turn may collapse.
    const now: i96 = 1 << 40;
    keeper.last_collapse = now;
    keepTurn(now + keep_period_ns);
    try std.testing.expectEqual(@as(usize, 0), f.collapses);
    try std.testing.expectEqual(@as(usize, 4), keptForTest(f.base).?.collapsed);
    keepTurn(now + collapse_gap_ns);
    try std.testing.expectEqualSlices(usize, &.{4}, f.collapsed_at[0..f.collapses]);
}

test "the keeper collapses no piece of an earlier grow" {
    const mib: usize = 1 << 20;
    // Two grows, of pieces 1 and 2, then 4 and 5: pieces 0 and 3 are
    // collapsed, the lag piece 5.
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    markGrown(f.base, 1, 3);
    markGrown(f.base, 4, 6);
    f.write(0, 13 * mib);
    _ = keepTurnsForTest(1 << 40, 8);
    try std.testing.expectEqualSlices(usize, &.{ 0, 3 }, f.collapsed_at[0..f.collapses]);
    try std.testing.expectEqual(@as(usize, 5), keptForTest(f.base).?.collapsed);
}

test "the keeper collapses no piece past the 64th that it made huge ahead" {
    const mib: usize = 1 << 20;
    // A Table written to 130 MiB, its pieces to 64 collapsed: piece 65,
    // the frontier's, fills small and may be collapsed, and none later.
    {
        aheads_for_test = true;
        defer aheads_for_test = false;
        var f: FakePages = .{ .base = fake_base };
        try fakeKeeperForTest(&f, 200 * mib);
        defer endFakeKeeperForTest(&f);
        f.write(0, 130 * mib);
        tables_lock.lock();
        keeper.tables[0].filled = 130 * mib;
        keeper.tables[0].written = 130 * mib;
        keeper.tables[0].collapsed = 65;
        tables_lock.unlock();
        var now: i96 = 1 << 40;
        var written: usize = 130 * mib;
        while (written < 142 * mib) : (written += 128 << 10) {
            f.write(written, written + (128 << 10));
            now = keepTurnsForTest(now, 1);
        }
        _ = keepTurnsForTest(now, 8);
        try std.testing.expect(f.aheads >= 4);
        for (f.collapsed_at[0..@min(f.collapses, f.collapsed_at.len)]) |piece| try std.testing.expectEqual(@as(usize, 65), piece);
        try std.testing.expect(keptForTest(f.base).?.collapsed >= 68);
    }
}

test "the keeper's fill budget of 2 MiB a turn counts the pieces it faults in huge: of two Tables reaching theirs in one turn, the second asks, and is faulted in at a later turn" {
    const mib: usize = 1 << 20;
    const kib: usize = 1 << 10;
    aheads_for_test = true;
    defer aheads_for_test = false;
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    const other = 32 * mib;
    try std.testing.expect(keepForTest(f.base + other, 16 * mib));
    defer _ = forgetForTest(f.base + other);
    // Both written to 16 KiB before piece 1 in a turn: one is faulted in,
    // and the other's piece asks.
    f.write(0, 2 * mib - 16 * kib);
    f.write(other, other + 2 * mib - 16 * kib);
    const now = keepTurnsForTest(1 << 40, 1);
    try std.testing.expectEqual(@as(usize, 1), f.aheads);
    try std.testing.expectEqual(2 * mib, keptForTest(f.base + other).?.hint);
    try std.testing.expectEqual(@as(u64, 1), keeper.stats.hints);
    // Written on, the second is faulted in.
    f.write(other + 2 * mib - 16 * kib, other + 2 * mib - 8 * kib);
    _ = keepTurnsForTest(now, 1);
    try std.testing.expectEqual(@as(usize, 2), f.aheads);
}

test "the keeper takes a turn at most once a millisecond while Tables are kept, and a monitor in a hurry puts it off up to 4" {
    const mib: usize = 1 << 20;
    var f: FakePages = .{ .base = fake_base };
    try fakeKeeperForTest(&f, 16 * mib);
    defer endFakeKeeperForTest(&f);
    const now: i96 = 1 << 40;
    keepTables(now, false);
    try std.testing.expectEqual(@as(u64, 0), keeper.turn);
    keeping.store(true, .monotonic);
    defer keeping.store(false, .monotonic);
    keepTables(now, false);
    try std.testing.expectEqual(@as(u64, 1), keeper.turn);
    keepTables(now + keep_period_ns - 1, false);
    try std.testing.expectEqual(@as(u64, 1), keeper.turn);
    keepTables(now + keep_period_ns, true);
    try std.testing.expectEqual(@as(u64, 1), keeper.turn);
    keepTables(now + keep_late_ns, true);
    try std.testing.expectEqual(@as(u64, 2), keeper.turn);
    keepTables(now + keep_late_ns + keep_period_ns, false);
    try std.testing.expectEqual(@as(u64, 3), keeper.turn);
}

test "past 512 kept Tables one more is not kept" {
    keeper.* = .{};
    defer keeper.* = .{};
    for (0..kept_max) |i| try std.testing.expect(keepForTest(fake_base + i * (4 << 20), 2 << 20));
    try std.testing.expect(!keepForTest(fake_base + kept_max * (4 << 20), 2 << 20));
    try std.testing.expectEqual(Forgot.forgotten, forgetForTest(fake_base + 7 * (4 << 20)));
    try std.testing.expect(keepForTest(fake_base + kept_max * (4 << 20), 2 << 20));
    for (0..kept_max + 1) |i| _ = forgetForTest(fake_base + i * (4 << 20));
    try std.testing.expectEqual(@as(usize, 0), keeper.high);
}

test "Tables are kept only on Linux, under `madvise` for huge pages with a `defrag` that compacts" {
    keeps_for_test = true;
    defer keeps_for_test = false;
    defer stopKeeper();
    defer if (builtin.os.tag == .linux) useBuddyinfoForTest(null);
    if (builtin.os.tag != .linux) {
        startKeeper();
        try std.testing.expect(!keepsTables());
        return;
    }
    const cases = [_]struct { enabled: []const u8, defrag: []const u8, keeps: bool }{
        .{ .enabled = thp_enabled_madvise, .defrag = thpDefragForTest("madvise"), .keeps = true },
        .{ .enabled = thp_enabled_madvise, .defrag = thpDefragForTest("always"), .keeps = true },
        .{ .enabled = thp_enabled_madvise, .defrag = thpDefragForTest("defer+madvise"), .keeps = true },
        .{ .enabled = thp_enabled_madvise, .defrag = thpDefragForTest("defer"), .keeps = false },
        .{ .enabled = thp_enabled_madvise, .defrag = thpDefragForTest("never"), .keeps = false },
        .{ .enabled = thp_enabled_always, .defrag = thpDefragForTest("madvise"), .keeps = false },
        .{ .enabled = thp_enabled_never, .defrag = thpDefragForTest("madvise"), .keeps = false },
    };
    for (cases) |c| {
        stopKeeper();
        useThpForTest(c.enabled, c.defrag);
        try std.testing.expect(!keepsTables());
        startKeeper();
        try std.testing.expectEqual(c.keeps, keepsTables());
    }
}

/// Test only: the mapping that holds `p`, from /proc/self/smaps: its
/// bounds, and its bytes in huge pages (`AnonHugePages`).
fn mappingForTest(p: usize) !struct { lo: usize, hi: usize, huge: usize } {
    const linux = std.os.linux;
    const fd: i32 = @intCast(@as(isize, @bitCast(linux.open("/proc/self/smaps", .{}, 0))));
    if (fd < 0) return error.NoSmaps;
    defer _ = linux.close(fd);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(std.testing.allocator);
    while (true) {
        try buf.ensureUnusedCapacity(std.testing.allocator, 64 << 10);
        const n: isize = @bitCast(linux.read(fd, buf.unusedCapacitySlice().ptr, buf.unusedCapacitySlice().len));
        if (n < 0) return error.NoSmaps;
        if (n == 0) break;
        buf.items.len += @intCast(n);
    }
    var lines = std.mem.splitScalar(u8, buf.items, '\n');
    var lo: usize = 0;
    var hi: usize = 0;
    var inside = false;
    while (lines.next()) |line| {
        if (std.mem.indexOfScalar(u8, line, '-')) |dash| if (std.mem.indexOfScalar(u8, line, ' ')) |sp| if (dash < sp) {
            lo = std.fmt.parseInt(usize, line[0..dash], 16) catch continue;
            hi = std.fmt.parseInt(usize, line[dash + 1 .. sp], 16) catch continue;
            inside = lo <= p and p < hi;
            continue;
        };
        if (inside and std.mem.startsWith(u8, line, "AnonHugePages:")) {
            var words = std.mem.tokenizeScalar(u8, line["AnonHugePages:".len..], ' ');
            const kb = try std.fmt.parseInt(usize, words.next() orelse return error.NoMapping, 10);
            return .{ .lo = lo, .hi = hi, .huge = kb << 10 };
        }
    }
    return error.NoMapping;
}

test "on Linux a kept Table asks for nothing, is a mapping of its own beside another, keeps its region unadvised when a reading at the floor withdraws the advice that was asked, and gives back its gap with it" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const mib: usize = 1 << 20;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    keeper.* = .{};
    defer keeper.* = .{};
    keeping.store(true, .monotonic);
    defer keeping.store(false, .monotonic);
    withdraws_for_test = true;
    defer withdraws_for_test = false;
    const t = reserveTable(24 * mib).?;
    const u = reserveTable(6 * mib + 4096).?;
    const at = @intFromPtr(t);
    try std.testing.expect(keptForTest(at) != null);
    try std.testing.expect(keptForTest(@intFromPtr(u)) != null);
    for ([_]usize{ at, at + 2 * mib, at + 22 * mib }) |p| {
        try std.testing.expect(!try advisedHugeForTest(p));
        try std.testing.expect(!try advisedSmallForTest(p));
    }
    // Reserved with no system call: its gap is not yet apart.
    try std.testing.expect(!try vmFlagForTest(at + 24 * mib, "dd"));
    try std.testing.expect(!keptForTest(at).?.split);
    // Split, as the keeper does before a first collapse: each its own
    // mapping, its gap past it left out of a core dump.
    splitKept(keptForTest(at).?);
    splitKept(keptForTest(@intFromPtr(u)).?);
    try std.testing.expect(try vmFlagForTest(at + 24 * mib, "dd"));
    try std.testing.expect(!try vmFlagForTest(at, "dd"));
    // The first Table of a region shares its mapping with the region's
    // head, which no Table takes.
    const m = try mappingForTest(at);
    try std.testing.expect(m.lo <= at);
    try std.testing.expectEqual(at + 24 * mib, m.hi);
    const n = try mappingForTest(@intFromPtr(u));
    try std.testing.expectEqual(@intFromPtr(u), n.lo);
    try std.testing.expectEqual(@intFromPtr(u) + 8 * mib, n.hi);
    // A reading at the floor withdraws what asked, not the kept Tables'.
    @memset(t[0 .. 3 * mib], 5);
    huge_asked.store(true, .monotonic);
    useBuddyinfoForTest(buddyinfo_fragmented);
    try std.testing.expect(!hugeFree());
    try std.testing.expect(!huge_asked.load(.monotonic));
    try std.testing.expect(!try advisedSmallForTest(at + 2 * mib));
    // Given back with its gap: the next Table that takes the range reads
    // zeros, and is kept there.
    try std.testing.expect(unreserveTable(t, 24 * mib));
    try std.testing.expectEqual(@as(?KeptTable, null), keptForTest(at));
    try std.testing.expectEqual(@as(usize, 0), try residentForTest(t, 4 * mib));
    const v = reserveTable(24 * mib).?;
    try std.testing.expectEqual(at, @intFromPtr(v));
    try std.testing.expect(!try vmFlagForTest(at + 4 * mib, "dd"));
    for (v[0 .. 3 * mib]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    try std.testing.expect(unreserveTable(v, 24 * mib));
    try std.testing.expect(unreserveTable(u, 6 * mib + 4096));
    try std.testing.expectEqual(@as(usize, 0), keeper.high);
    // With 512 kept, a Table follows the rule of those not kept: it asks
    // for huge pages past its first 2 MiB, from a region that is not kept.
    useBuddyinfoForTest(buddyinfo_plenty);
    const mine = try allocator.alloc(u8, prefault_big);
    defer allocator.free(mine);
    const lead = leadForTest();
    defer lead.end();
    for (0..kept_max) |i| try std.testing.expect(keepForTest(fake_base + i * (4 << 20), 2 << 20));
    defer for (0..kept_max) |i| {
        _ = forgetForTest(fake_base + i * (4 << 20));
    };
    const over = reserveTable(24 * mib).?;
    try std.testing.expectEqual(@as(?KeptTable, null), keptForTest(@intFromPtr(over)));
    try std.testing.expect(try advisedHugeForTest(@intFromPtr(over) + 2 * mib));
    try std.testing.expect(unreserveTable(over, 24 * mib));
}

/// Test only: whether this Linux can run the keeper for real: huge
/// pages only where asked (not `always`, nor `never`, where a piece that
/// asks gets none), `MADV_COLLAPSE`, and free 2 MiB blocks.
fn keeperRunsHereForTest() bool {
    if (builtin.os.tag != .linux) return false;
    useBuddyinfoForTest(null);
    const mode = readThpMode();
    if (mode.by_default or mode.off) return false;
    if (freeHugeNow().blocks < 64) return false;
    const len = 2 * huge_page;
    const raw = std.posix.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0) catch return false;
    defer std.posix.munmap(raw);
    const at = std.mem.alignForward(usize, @intFromPtr(raw.ptr), huge_page);
    if (at + huge_page > @intFromPtr(raw.ptr) + len) return false;
    @memset(@as([*]u8, @ptrFromInt(at))[0..huge_page], 1);
    return std.os.linux.errno(std.os.linux.madvise(@ptrFromInt(at), huge_page, madv_collapse)) == .SUCCESS;
}

/// Test only: byte `i` of a Table the tests write, `seed`'s.
fn keptByteForTest(i: usize, seed: usize) u8 {
    return @truncate((i *% 2654435761) >> 13 ^ seed);
}

test "on Linux, with the keeper turning, a kept Table written 9 MiB has pieces 0 to 2 huge pages, its lag and frontier pieces small, no more than a step resident past what it wrote, and its bytes" {
    if (!keeperRunsHereForTest()) return error.SkipZigTest;
    const mib: usize = 1 << 20;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    keeper.* = .{};
    defer keeper.* = .{};
    keeping.store(true, .monotonic);
    defer keeping.store(false, .monotonic);
    const t = reserveTable(16 * mib).?;
    defer _ = unreserveTable(t, 16 * mib);
    const at = @intFromPtr(t);
    var now: i96 = 1 << 40;
    var i: usize = 0;
    while (i < 9 * mib) : (i += 1) {
        t[i] = keptByteForTest(i, 0);
        if (i % (512 << 10) == 0) now = keepTurnsForTest(now, 1);
    }
    now = keepTurnsForTest(now, 8);
    const k = keptForTest(at).?;
    try std.testing.expectEqual(@as(usize, 3), k.collapsed);
    try std.testing.expect(k.split);
    const m = try mappingForTest(at);
    try std.testing.expect(m.lo <= at);
    try std.testing.expectEqual(at + 16 * mib, m.hi);
    try std.testing.expectEqual(3 * huge_page, m.huge);
    try std.testing.expect(try residentForTest(t, 16 * mib) <= 9 * mib + huge_page);
    for (t[0 .. 9 * mib], 0..) |byte, j| try std.testing.expectEqual(keptByteForTest(j, 0), byte);
}

test "on Linux, with the keeper turning and making pieces huge ahead, a kept Table written 9 MiB has pieces 0 to 2 huge pages at least, nothing resident past its frontier's piece, which ends more than 512 KiB past it, and its bytes" {
    if (!keeperRunsHereForTest()) return error.SkipZigTest;
    const mib: usize = 1 << 20;
    aheads_for_test = true;
    defer aheads_for_test = false;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    keeper.* = .{};
    defer keeper.* = .{};
    keeping.store(true, .monotonic);
    defer keeping.store(false, .monotonic);
    const t = reserveTable(16 * mib).?;
    defer _ = unreserveTable(t, 16 * mib);
    const at = @intFromPtr(t);
    var now: i96 = 1 << 40;
    var i: usize = 0;
    // A turn every 16 KiB written, so the keeper sees the frontier
    // within 32 KiB of each piece before the program reaches it.
    while (i < 9 * mib) : (i += 1) {
        t[i] = keptByteForTest(i, 7);
        if (i % (16 << 10) == 0) now = keepTurnsForTest(now, 1);
    }
    now = keepTurnsForTest(now, 8);
    const k = keptForTest(at).?;
    try std.testing.expect(keeper.stats.hints >= 1);
    try std.testing.expect(keeper.stats.ahead_tries >= 1);
    try std.testing.expect(k.collapsed >= 2);
    // Its huge pages, over the mappings a piece made huge ahead splits.
    var huge: usize = 0;
    var p = at;
    while (p < at + 16 * mib) {
        const m = try mappingForTest(p);
        huge += m.huge;
        p = m.hi;
    }
    try std.testing.expect(huge >= 3 * huge_page);
    // Piece 4 asked at 7.5 MiB and is whole, faulted in by the keeper or
    // the program; piece 5 is more than `ahead_near` away, so nothing
    // past 10 MiB is resident.
    try std.testing.expect(try residentForTest(t, 16 * mib) <= 10 * mib);
    for (t[0 .. 9 * mib], 0..) |byte, j| try std.testing.expectEqual(keptByteForTest(j, 7), byte);
}

const KeptRun = struct {
    table: [*]u8,
    stop: std.atomic.Value(bool) = .init(false),

    fn keep(r: *KeptRun) void {
        var now: i96 = 1 << 40;
        while (!r.stop.load(.acquire)) now = keepTurnsForTest(now, 1);
    }
};

test "on Linux a kept Table written on one thread while the keeper turns on another keeps every byte, under 20 seeds, with pieces made huge ahead and without" {
    if (!keeperRunsHereForTest()) return error.SkipZigTest;
    const mib: usize = 1 << 20;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    keeper.* = .{};
    defer keeper.* = .{};
    keeping.store(true, .monotonic);
    defer keeping.store(false, .monotonic);
    defer aheads_for_test = false;
    for ([_]bool{ false, true }) |aheads| {
        aheads_for_test = aheads;
        for (1..21) |seed| {
            var rng: std.Random.DefaultPrng = .init(seed);
            const t = reserveTable(12 * mib).?;
            var run: KeptRun = .{ .table = t };
            const keeper_thread = try std.Thread.spawn(.{}, KeptRun.keep, .{&run});
            var i: usize = 0;
            while (i < 7 * mib) {
                const chunk = @min(7 * mib - i, rng.random().intRangeAtMost(usize, 1, 256 << 10));
                for (t[i .. i + chunk], i..) |*b, j| b.* = keptByteForTest(j, seed);
                i += chunk;
                if (rng.random().boolean()) std.Thread.yield() catch {};
            }
            run.stop.store(true, .release);
            keeper_thread.join();
            for (t[0 .. 7 * mib], 0..) |byte, j| try std.testing.expectEqual(keptByteForTest(j, seed), byte);
            try std.testing.expect(unreserveTable(t, 12 * mib));
        }
        try std.testing.expectEqual(@as(usize, 0), keeper.high);
    }
}

var table_for_test: [*]u8 = undefined;

fn dropTableForTest() void {
    collapse_hook_for_test = null;
    std.debug.assert(unreserveTable(table_for_test, 8 << 20));
}

test "on Linux a kept Table dropped while the keeper collapses its piece is given back once the collapse returns, and the next Table there reads zeros" {
    if (!keeperRunsHereForTest()) return error.SkipZigTest;
    const mib: usize = 1 << 20;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    keeper.* = .{};
    defer keeper.* = .{};
    keeping.store(true, .monotonic);
    defer keeping.store(false, .monotonic);
    const t = reserveTable(8 * mib).?;
    table_for_test = t;
    @memset(t[0 .. 6 * mib], 9);
    collapse_hook_for_test = dropTableForTest;
    defer collapse_hook_for_test = null;
    const live = table_live.load(.monotonic);
    _ = keepTurnsForTest(1 << 40, 4);
    try std.testing.expectEqual(@as(?*const fn () void, null), collapse_hook_for_test);
    try std.testing.expectEqual(@as(?KeptTable, null), keptForTest(@intFromPtr(t)));
    try std.testing.expectEqual(live - 1, table_live.load(.monotonic));
    try std.testing.expectEqual(@as(usize, 0), try residentForTest(t, 8 * mib));
    const u = reserveTable(8 * mib).?;
    defer _ = unreserveTable(u, 8 * mib);
    try std.testing.expectEqual(@intFromPtr(t), @intFromPtr(u));
    for (u[0 .. 6 * mib]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
}

test "on Linux a grow of a kept Table faults its pieces wholly inside what it pushes in huge, which the keeper does not collapse again, and the Table's range given back asks for nothing" {
    if (!keeperRunsHereForTest()) return error.SkipZigTest;
    const mib: usize = 1 << 20;
    useBuddyinfoForTest(buddyinfo_plenty);
    defer useBuddyinfoForTest(null);
    keeper.* = .{};
    defer keeper.* = .{};
    keeping.store(true, .monotonic);
    defer keeping.store(false, .monotonic);
    const t = reserveTable(16 * mib).?;
    const at = @intFromPtr(t);
    // From 1 MiB to 9 MiB: pieces 1 to 3 whole.
    populateTable(at, 1 * mib, 9 * mib);
    try std.testing.expectEqual(8 * mib, try residentForTest(t + 1 * mib, 8 * mib));
    try std.testing.expect(try advisedHugeForTest(at + 2 * mib));
    try std.testing.expect(!try advisedHugeForTest(at));
    try std.testing.expect(!try advisedHugeForTest(at + 8 * mib));
    try std.testing.expectEqual(3 * huge_page, (try mappingForTest(at + 2 * mib)).huge);
    @memset(t[0 .. 1 * mib], 3);
    _ = keepTurnsForTest(1 << 40, 8);
    const k = keptForTest(at).?;
    try std.testing.expectEqual(@as(usize, 1), k.grown_from);
    try std.testing.expectEqual(@as(usize, 4), k.grown_to);
    try std.testing.expect(k.collapsed >= 2);
    try std.testing.expect(unreserveTable(t, 16 * mib));
    const u = reserveTable(16 * mib).?;
    defer _ = unreserveTable(u, 16 * mib);
    try std.testing.expectEqual(at, @intFromPtr(u));
    try std.testing.expect(!try advisedHugeForTest(at + 2 * mib));
    for (u[0 .. 9 * mib]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
}
