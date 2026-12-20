# The fast core gate (proposal)

`tools/fast-core` gives a pull request the core suite's guarantee by
running only what the change can affect. Full `core`
(`swarm test/rig.rip`, `tools/burst-core`) stays for tags and nightly
runs, and is the fallback whenever the fast gate says so. This page
proposes how [gates.md](gates.md) and AGENTS.md would use it; the owner
and the lead decide, and until they do, the gate rules are unchanged.

## How it works

1. **The same jobs.** The runner lists every job the core would queue
   (`RIG_FAST_PLAN=FILE rip test/rig.rip`), so the two never disagree on
   what the core is. A job that runs is checked by the runner's own
   `perform`, in shards of jobs, each shard one Ripsaw task
   (`RIG_FAST_SHARD`): no Ripsaw task per case.
2. **Stage A, every job.** Each job gets a key. A `test` or `bomb` case's
   starts from `rig batch build --keys`, which checks and emits every
   program of each pack as its build would, and prints a hash of all the
   build reads for it: every module, shim and embedded file, the
   runtime, the pack's runtime configuration, the mode and its flags,
   libc, and the Zig (with the host's name). It builds nothing; the whole
   core's keys take about 20 s.
3. **Stage B, only the misses.** A job runs when the cache holds no pass
   for its key, when it is on the always-run list, or when the canary
   picks it. The packs of the cases that run are built whole, as the
   core builds them, in the build store. Shards hold about 90 s of work
   each, by the jobs' last recorded times (`times.json` in the cache),
   and the longest start first.
4. **Canary.** A seeded random 2% of the hits run again (`--canary`,
   `--seed`; the seed is logged). One whose result differs from the
   cached one (its verdict, or a digest of each run's status, stdout and
   stderr) fails the run with `cache unsound: fall back to full core`
   and the entry's provenance.

## The keys

Every key also names the runner (test/rig.rip's hash), rig's settings
(the RIG_ variables the runner counts), Zig's version, and the host's
OS and CPU.

| Job | Key |
|---|---|
| `test`, `bomb` (debug and release) | the program's build key, src/main.zig and src/macho_seal.zig (how `rig batch build` links and `rig batch run` runs a program), and the job: expected output and errors, options, seeds, environment, and its program's files. A program its pack leaves out (rejected, or built alone) has no key and always runs |
| `fail`, `fix`, `warn`, `code`, `accept`, `parse`, `facts`, `torture` | bin/rig's hash, test/hints.py, test/hints-allow, the job: they run whenever the compiler changes |
| scripts of test/cli | bin/rig's and bin/rig-oracle's hashes, Zig, the script, and every tracked file but those of the trees the script and its helpers never name |
| `unit` | every tracked file but docs/, examples/, bench/, editors/, formal/, tools/, misc/, and test/{rig,cli,views,torture}/; Zig |
| packs | none: a pack builds when one of its cases runs |

## Always run

- The oracle's jobs, the views sample, the generated files' checks, and
  the oracle's lint (cheap, or cached by their own `.passed` keys).
- Every case of a `concurrency-*` file, and every case with `seeds:` or
  `timeout:`.
- Every case whose program names `std.task`, `std.time`,
  `std.datetime`, `std.os`, `std.file`, `std.random`, `std.net`,
  `std.http`, `std.io`, `std.terminal`, `std.par`, or `std.shared`: the
  clock, the environment, the file system, the network, randomness, or
  scheduling.
- The scripts whose checks read time or load (`ALWAYS_SCRIPTS`: the
  preemption, spread, start, clock and deadlock scripts of FLAKES.md).

## The ownership path rule

A change under `src/ownership/`, `src/ownership.zig`, `src/check/`, or
`test/oracle/` since the base (`--base`, default the merge base with
origin/main) also runs every generated ownership test (`views-full`) and
the oracle's jobs, whatever the keys say: a checker change can change
verdicts on programs outside the core's cases.

## The cache

One file per key that passed, under `--cache` (default
`RIG_FAST_CACHE`, else `rig-fast-cache` in the git directory). Each
records its job, its result's digest, and where it came from: the rig
commit, the last commit that changed the runtime's files, Zig's
version, the host, and the time. Only `--record` writes it: a run on
each main commit records the jobs it ran (its misses and canaries); a
pull request's run only reads it. Entries are never edited; a key that
changes is a new entry.

## Proposed use

| Change | Gate |
|---|---|
| Any PR | `tools/fast-core --base MERGE_BASE` on a quiet Ripsaw host, in place of `core`; GREEN is exit 0 |
| Main, after each merge | `tools/fast-core --record` (fills the cache for the next PRs) |
| Tag, release, nightly | full `core` (`tools/burst-core`) as today |
| Exit 4 (`cache unsound`) | full `core` for that PR, and the canary's entry reported as a bug in the keys |

The other gates of gates.md (Trig's, loco's, the bench guards,
views-full for ownership changes, the projection gates) are unchanged.

Exit status: 0 green; 1 a job failed twice; 2 usage or setup; 3 needs
triage (a crash or a hang that passed on its second try); 4 cache
unsound.
