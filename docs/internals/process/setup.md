# Setting up a machine

From nothing to a green core suite on a new machine (macOS or Linux).
The layout below is the one the tools assume: every repository under
`~/Data/Code/`, Rig's worktrees under `~/Data/Code/worktrees/rig/`.

## 1. Toolchain

| Tool | Version | How | Used by |
|---|---|---|---|
| **Zig** | 0.17.0, pinned in `mise.toml` | `mise install` in the checkout (or Zig's own download) | building `bin/rig`; `rig` runs the `zig` on `PATH`, or `$ZIG` |
| **Nexus** | 2.4.0 | clone and build it beside Rig (step 2) | every build: the parser is generated from `rig.grammar` |
| **Bun** | 1.4 or later | Bun's installer (bun.sh) | Rip and Swarm run on it |
| **Rip and Swarm** | Rip's main | `git clone git@github.com:shreeve/rip ~/Data/Code/rip`, then in it `bun install && bun run global`, which links `rip` and `swarm` into `~/.bun/bin` | `swarm test/rig.rip`, the test runner |
| **bash, GNU `timeout`** (or `gtimeout`), **perl** | any recent | the system, or Homebrew's coreutils on macOS | the scripts of `test/cli` |
| **Python 3** | 3.15 is what runs here | the system or Homebrew | `test/views/views.py`, `tools/*.py`, the projection and cost tools in the records |
| **A scheduler** | Ripsaw (all three machines) | Go 1.24+; clone it (step 2), then `go build -o ~/.local/bin/ripsaw ./cmd/ripsaw` in `~/Data/Code/ripsaw` | every CPU-heavy job ([machines.md](machines.md)) |
| **`wt`** | the owner's script | a bash script in `~/bin/wt`, kept in no repository: copy it over. It puts worktrees under `$WT_ROOT/{project}/{branch}` and defaults `WT_ROOT` to the owner's `/Users/shreeve/Data/Code/worktrees`: another user sets `WT_ROOT=~/Data/Code/worktrees` | `wt new NAME [BASE]`, `wt done NAME` |
| **gh** | any | GitHub's CLI, logged in | PRs, merges, releases |

Without `wt`, `git worktree add ~/Data/Code/worktrees/rig/NAME -b NAME
origin/main` makes the same worktree.

## 2. Repositories

```sh
mkdir -p ~/Data/Code && cd ~/Data/Code
git clone git@github.com:shreeve/rig.git      # the main checkout: never work in it
git clone git@github.com:shreeve/nexus.git    # required: the build finds ../nexus/bin/nexus
(cd nexus && git checkout v2.4.0 && zig build -Doptimize=safe)
git clone git@github.com:shreeve/trig.git     # optional: the suite's oracle.trig job and tools/emit-diff read it;
                                              # without it, or on the Mac without TRIG, the oracle area does not check Trig
git clone git@github.com:shreeve/loc.git      # optional: loco's light gate
git clone git@github.com:shreeve/ripsaw.git   # the scheduler: build it as section 1 says
git clone git@github.com:shreeve/runbooks.git # optional: burst's runbook, host-gcp-burst/
```

How the build finds Nexus: `zig build -Dnexus=PATH`, else `$NEXUS`,
else `nexus/bin/nexus` in the nearest parent directory of the checkout
(`build.zig`). Trig is read from `$TRIG`, default `~/Data/Code/trig`;
the suite skips its job when it is absent. Nothing else outside the
checkout is read by the build or the core suite.

## 3. Environment variables

The ones the tools and the suite read; `bin/rig --help` lists most of
the compiler's:

| Variable | What |
|---|---|
| `RIG_UNIT_LAUNCHER` | leave it unset: the runner then sends each build and case through Ripsaw (`ripsaw` on `PATH`; a cold pool starts on demand) and stops with an error when Ripsaw is missing. Another command replaces Ripsaw (its builds then get `-j1`, and queue time counts against each case's limit); an empty value runs everything directly, for local development only |
| `RIG_OUT_DIR` | where `rig` writes the emitted package and its Zig; give each parallel job its own |
| `RIG_BUILD_STORE` | a build store shared by every program and checkout (the suite sets its own) |
| `RIG_STD` | read `std/` from this folder instead of the copy built into `bin/rig` |
| `NEXUS`, `ZIG`, `TRIG` | the Nexus binary, the Zig binary `rig` runs, a Trig checkout |
| `RIG_SANITIZE=1`, `RIG_LEAK_TRACE=1`, `RIG_SEED=N` | crash on freed memory, leaks with stacks, a test seed |
| `RIG_PROJECTION_VERIFY=1`, `RIG_PROJECTION_STATS=1` | the read-view projection checked, or its redundant `?`s printed |
| `RIG_SELF_CHECK_HANDED=empty`, `=written`, `=untold` | a fault for `test/cli/hands_on.sh`: the list of what a call hands on (`sema.handedFor`) is empty for each parameter with a bound, or in the order that the bounds are written, which `src/handed.zig` must catch; with `-unchecked` after it that check is left out, and Zig must stop the build; `=untold` hides the other modules from `src/handed.zig`, which then cannot tell, and that stops the build too; only a self-check build reads it |
| `RIG_SELF_CHECK_FALLIBLE=call`, `=all` | a fault for `test/cli/fallible_args.sh`: a call may make a type parameter `X!`, which the check of each instance (`misplacedArgs`) must then stop; with `=all` that is left out too, and what the type owns (`sema.holdsIn`) must stop a copy of it; only a self-check build reads it |
| `RIG_SELF_CHECK_EACH=missing`, `=written` | a fault for `test/cli/each_record.sh`: check records no values for a constant that wraps beside a type parameter (`each_constants`), or other values, which emit's lookup must catch; only a self-check build reads it |
| `RIG_SELF_CHECK_NEST=1` | a fault for `test/cli/older_views.sh`: each younger name that an older one views is declared in a Zig block of its own, which emit's own check must catch; only a self-check build reads it |
| `RIG_SELF_CHECK_PROJECTION=0` | the projection off; only a self-check build reads it: `-Dself-check=true`, as the suite's rig, or a debug build, which is one by default (`tools/emit-equal`, gates.md "Rule off"); `tools/no-projection-switch RIG` shows that a plain build does not |
| `RIG_NO_CRASH_REPORT=1` | no crash report (scripts that expect crashes) |
| `RIG_GATE_CACHE` | `tools/burst-core`'s caches kept between gates (`~/cpuq/caches/rig-gate`; empty: none) |
| `RIG_GATE_ZIG_CACHE_GB` | the size at which `tools/burst-core` starts Zig's cache afresh (24) |
| `RIG_GATE_RUNS` | where `tools/burst-core` keeps each gate's first-pass record (`~/gate-logs/runs`) |
| `RIG_SUITE_W` | `tools/burst-core`'s worker count (64) |
| `RIG_VIEWS_MAX`, `RIG_PROJ_MAX` | the most views shards, and the most tasks of one projection run, live at once; given to `tools/release-gates start`, they hold a release's gates below what the CPUs and the memory allow |

`RIG_NO_CPUQ` is still set by older scripts (`tools/generic-diff.py`
among them); the compiler no longer reads it.

## 4. Verify

In a fresh worktree, never in the main checkout:

```sh
git -C ~/Data/Code/rig fetch -q --tags --force origin
git -C ~/Data/Code/rig worktree add --detach ~/Data/Code/worktrees/rig/verify origin/main
cd ~/Data/Code/worktrees/rig/verify
mise install                                             # Zig 0.17.0
ripsaw run -l rig:build -t 30m -- zig build -j1          # bin/rig
bin/rig --version                                        # rig 0.7.x
RIG_OUT_DIR=$(mktemp -d) bin/rig run examples/hello.rig  # hello, rig
swarm test/rig.rip -q                                    # RIG_UNIT_LAUNCHER unset; no -w under Ripsaw
```

The last line is the core suite; it is green when it ends with no job
died (`.swarm/died` empty). The first run builds every pack and takes
longer than the two to three minutes of a warm run. Afterwards
`git -C ~/Data/Code/rig worktree remove --force ~/Data/Code/worktrees/rig/verify`
removes the worktree.

## 5. The other machines (optional)

- **pup:** `ssh pup`, an alias in `~/.ssh/config` for an address on the
  owner's local network; reachable only from there. Its work goes
  through Ripsaw ([machines.md](machines.md)).
- **burst:** a GCP Spot VM. Starting and stopping it needs the runbook
  (`git@github.com:shreeve/runbooks`, folder `host-gcp-burst/`), the
  `gcloud` CLI logged in to an account with rights on its GCP project,
  and the ssh key the runbook's config names. `./start` writes the
  `burst` alias into `~/.ssh/config.d/burst` (a new address every
  start); `./stop` stops it. Its tools are in the runbook's README.

## 6. What the owner carries over

These live in no repository and are the owner's to move:

- **ssh keys** for GitHub, pup, and burst, and the `~/.ssh/config`
  entries for pup; **gcloud credentials** for burst; **gh**'s login.
- **`~/bin/wt`** and **`send-imessage`** (texts to the owner; macOS
  Messages only). The owner wants one short text on each status change
  ([rules.md](rules.md), "Asking him"); on a machine without the tool,
  ask him which channel to use.
- **The projection corpus** (3.2 MB), which the projection gates read
  ([gates.md](gates.md)): download it from the v0.7.4 release and check
  its SHA-256, as the
  [record](../../history/records/2026-12/projection/README.md#the-corpus)
  shows; its generator is in the record's tools.
- **The notes folder** `~/Data/Code/Claude/rig/rig/`: session logs,
  probes, raw gate output. What was decided from it is in this
  repository; the rest is history, but for two things that are only
  there: the design of 0.8's standard library (`v1/api/stdlib-api.md`),
  whose order of work and open decisions are beside this folder in
  `~/Data/Code/Claude/rig/builder/080/PLAN.md`; and test generators not
  taken into [test/search](../../../test/search/README.md), in
  `~/Data/Code/Claude/rig/builder/after-0713/hunt/`.
- **Claude's memory** for this project
  (`~/.claude/projects/-Users-shreeve-Data-Code-rig/memory/`). Its
  lasting rules, principles, and machine practice were moved into
  [rules.md](rules.md), [machines.md](machines.md), the
  [ROADMAP](../../ROADMAP.md), [IDEAS](../../IDEAS.md), and the
  [backlog](../backlog.md) on 2026-12-16; it need not travel. What is
  left is history, some of it stale (mete, cpuq, `--auto` merges,
  retired sessions), and where it differs from these docs, the docs win.
