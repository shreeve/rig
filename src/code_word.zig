//! The word in which `bin/rig` writes, after the link, where a preempted
//! program's own code lies, and which the runtime reads as `main` starts
//! (`sched.findCode`): after BOLT laid an executable out again
//! (src/bolt.zig), and after the Mac's link (src/macho_seal.zig). The
//! runtime and `bin/rig` both import this file, written beside the
//! runtime as `rig/code_word.zig`, so they agree on its layout.

/// The most ranges the word holds.
pub const max_ranges = 64;

/// What the word starts with, by which `bin/rig` finds it in an ELF
/// executable.
pub const magic = "rig-code-ranges!";

/// The section that holds the word alone on Mach-O, where a release
/// build merges the runtime's variables and leaves the word no symbol.
pub const macho_segment = "__DATA";
pub const macho_section = "__rig_word";

/// `n` ranges of addresses as linked, `self` the word's own address as
/// linked: where a position-independent executable is loaded, each moves
/// by as much as the word did. `n` of zero, as it is built, means no
/// ranges were written.
pub const CodeWord = extern struct { magic: [16]u8, n: u64, self: u64, at: [max_ranges][2]u64 };
