# Review: Ripsaw rollout changes for Rig 0.7.4 (2026-12-15)

Reviewed:

- `~/Documents/Ripsaw-tests/rollout/native/rig-release/` (runner patches)
- `~/Documents/Ripsaw-tests/rollout/native/burst-idle/` (idle guard diff)

Both folders' SHA256SUMS verify OK. No revised patch was posted while I worked.

## Verdicts

| Change | Verdict |
| --- | --- |
| 1. Runner patch (`test/rig.rip`, `tools/no-swap`) | **Merge after fixes.** R1 and R2 block it. The Ripsaw path itself is sound on the Mac. |
| 2. burst idle guard | **Merge after fixes.** B1 and B2 block it, and B3 should be fixed. Never install it while mete still runs work on burst. |

## 1. Runner patch

### Setup

- origin/main is 236252c0a, so `rig-runner-236252c0a.patch` applies to main directly and no detached checkout was needed. `git apply --check` passed, and so did the apply.
- The ab07fad73 patch is the same change on the rule074 branch. It also keeps `c.env` in `checkFail` and `checkRunWith`.

### Findings

**R1. Blocking: the patch deletes the mete path.** `meteLauncher`, `meteShares`, `buildWorkers`, the mete `-t`/`--expect`/`-m` flags in `run`, the `rig:build -c k -m 16G --max 1` launcher and the trig `--max 1 -m 48G` launcher are all gone.
- On pup and burst, with no `ripsaw` on PATH, `defaultLauncher()` returns `''`. The whole suite would then run unpooled with no warning.
- Setting `RIG_UNIT_LAUNCHER='mete run …'` by hand does not help. `run` then treats mete as a generic launcher:
  - no `-t`, so the queue wait eats the case's timeout again;
  - no `--expect`, so expected exits count as deaths;
  - no memory cap;
  - builds lose `rig:build` serialization and run at `-j1`.
- This confirms the manager's finding. On burst it also lets the idle guard see an empty pool while the suite runs.
- Fix: keep the old mete branches whole, and choose ripsaw, then mete, in that order. `r.scheduler` should collect both the `^mete: (?!waiting)` and the `^ripsaw: (?!SOLO job )` lines.

**R2. Blocking: there is no loud failure when no pool exists.**
- With neither tool on PATH, the runner falls back to direct runs silently.
- The old code also fell back silently when mete was present but `mete status` did not say `pool: running`.
- Fix: throw `rig.rip: neither ripsaw nor mete is available; set RIG_UNIT_LAUNCHER= (empty) to run unpooled`. Do the same when mete is on PATH but its pool is down.
- An explicitly empty `RIG_UNIT_LAUNCHER` stays the opt-out.

**R3. Low.** `launcher = []` when `RIPSAW_ACTIVE=1` turns the whole suite into direct runs if someone wraps Swarm in a task. The README forbids that, but nothing stops it. Fix: print one stderr line saying the suite is running inside a Ripsaw attempt, unpooled. This is the same as the old `METE_WORKER` behavior, so it is a nit.

**R4. Low (wording).** A program that writes `ripsaw: timeout` to stderr and exits 124 is classified correctly as a program exit. The message, though, reads `exit 124: ripsaw: timeout`, which looks like a scheduler line. Fix: prefix program stderr, for example `exit 124 (program stderr: …)`.

**R5. Info.**
- Build serialization with `--max-label 1` holds across sessions. One run waited roughly 100 s behind another session's `rig:build`. That matches mete's `--max 1`.
- On the Mac `memoryArgs` is empty, so no memory cap applies. mete's `-m` was not a hard cap there either.
- The trig launcher dropped `-t 5m`. That is harmless, because `run` appends the case's own `-t`.
- `tools/no-swap` read clean: strict path checks, `set -eu`, and it fails with 125 and a clear line. I could not run it, because there is no cgroup v2 host here.

### Must-keep checklist, Ripsaw path (Mac, tested)

| Requirement | Result |
| --- | --- |
| Per-case timeout | OK. A probe case with `# timeout: 3` reported `timed out after 3s`. |
| Queue wait does not eat the timeout | OK. `-t 2000ms`, queued about 3.5 s behind `--max-label 1`, then ran: exit 0. |
| Expected exits, including 134 | OK. runtime-raw-text's 26 bomb cases pass. Ripsaw returns 134 for SIGABRT, and the sh wrapper's code file keeps the real code. |
| Real 124 vs scheduler timeout | OK. Distinguished (see R4). |
| Per-case stderr files | OK. Program stderr goes to its own file. No `rig-run-*` files were left in `$TMPDIR`. |
| No orphans after a timeout | OK. A timeout with a background child, a client SIGTERM and a client SIGKILL all left no sleepers. A queued job whose client got SIGTERM never ran. |
| Case label passed | OK. `rig:unit`, `rig:build` and `rig:oracle-trig` all reach the scheduler. |
| Wide CLI cases | OK. task_spread and a 4-process probe were measured at about 3.5 CPUs in `ripsaw status`. |
| Loud failure with no pool | **FAIL** (R2) |
| mete on pup/burst | **FAIL** (R1) |

### Mac runs

All runs used a fresh login zsh with `RIG_UNIT_LAUNCHER`, `RIPSAW_ACTIVE` and `METE_WORKER` unset. `ripsaw` resolved to `~/.local/bin/ripsaw`, mete was absent, and Swarm ran outside the pool with `-w 2`. A status watcher sampled the pool every 2 s.

- **CLI:** `cli.task_spread` (cpus 4) and three throwaway probes (timeout, fake 124, wide). Only the two probes meant to fail died, each for the right reason.
- **Areas:** `runtime-raw-text` and `types-simd` (208 jobs). The patched runner passed 208/208. The unpatched runner, through `RIG_UNIT_LAUNCHER='ripsaw run -l rig:unit --'` so it stayed pooled, also passed 208/208 with an identical `.swarm/done` set.
- **Nothing unpooled:** every `run()` and build went through `ripsaw run`. The watcher saw only `rig:build` and `rig:unit`, plus other sessions' work.
- **Cold pool:** a cold autostart in a scratch HOME was silent on stderr. Its automatic pool reports `idle 1m`.

## 2. burst idle guard

**B1. Blocking: the mete coverage is dropped.**
- The diff deletes the `~/.mete/{todo,live}` check and the pool-log freshness check.
- If the guard goes in before mete leaves burst, a queued, sleeping or I/O-bound mete task no longer holds the VM. Only the CPU check and `pgrep` remain.
- Fix: keep both mete checks alongside `pool_busy` until mete is removed from burst. They cost nothing once `~/.mete` is gone.

**B2. Blocking: "unreadable pool state holds shutdown" has no bound.**
- `ripsaw status` exits 1 with `ripsaw: no running pool` whenever no pool is up (tested).
- A pool also goes down:
  - when an automatic pool reaches its idle limit (the default is `idle 1m`, as on pop);
  - when the `--idle 0` service crashes or is stopped for an upgrade;
  - when it reports `cgroup_fallback` instead of `cgroup-v2`;
  - when its version differs from the client's after a client-only update.
- In every one of those cases the guard holds forever and burst bills forever.
- Proposed fix:
  1. In `burst-queue-state`, print `nopool` for the client's "no running pool" exit. With no pool, nothing can be queued, so treat it as pool-idle. The CPU, login and `pgrep` checks still apply.
  2. Add a structural check that does not need the client: any non-empty `cgroup.procs` under `/sys/fs/cgroup/**/ripsaw-work-*/**/attempt-*` means busy. That covers sleeping tasks even when status is unreadable.
  3. Cap the unknown hold:

     ```bash
     UNKNOWN=/run/burst-idle-unknown-since HOLD_MAX=60   # minutes
     # in pool_busy's failure branch:
     [[ -f $UNKNOWN ]] || date +%s > "$UNKNOWN"
     held=$(( ($(date +%s) - $(<"$UNKNOWN")) / 60 ))
     if (( held < HOLD_MAX )); then
       logger -t burst-idle-stop "Ripsaw status unknown ${held}/${HOLD_MAX} min, holding"
       return 0
     fi
     logger -p user.warning -t burst-idle-stop "Ripsaw status unknown ${HOLD_MAX} min: treating pool as idle"
     return 1
     # on any successful read: rm -f "$UNKNOWN"
     ```

     The worst case is then HOLD_MAX + IDLE = 70 billed minutes, and still never while the CPU check, a login, `pgrep` or the cgroup check sees work.

**B3. Medium: failures are silent.** `burst-queue-state` swallows the exception (`exc` is unused), so the journal only says "unknown". Fix: print `type(exc).__name__: exc` to stderr, and have the shell log it (`2>&1` into a variable, kept separate from stdout).

**B4. Low: race at the final probe.** Between the last `pool_busy` and `systemctl poweroff` there is a window of milliseconds. A client that arrives inside it loses its pool and fails loudly ("lost pool"), so the failure is not silent. That is acceptable with the handoff rule. Shrink the window by taking `$STAMP.pool`'s token just before poweroff and comparing it once more after `logger`. Better: have Ripsaw offer a drain or close-admission call that the guard sets first.

**B5. Low: set -e and quoting.**
- Inside `pool_busy`, `set -e` is inert because the function is only called in conditionals. Every failure is already handled explicitly, so this is fine.
- Pre-existing: an empty or garbled `$STAMP` makes `(( now - since ))` evaluate `since` as 0 or as an unset name. An empty stamp powers off at once. A non-numeric stamp aborts under `set -u`. Fix: `[[ $since =~ ^[0-9]+$ ]] || { echo "$now" > "$STAMP"; exit 0; }`.
- `runuser` every minute adds PAM session lines to the journal. This is cosmetic.
- Quoting is otherwise clean.

**B6. Info (verified correct).**
- A token change (new PID or launch count) resets the idle clock. That includes jobs that started and ended between two looks, and the first look after a reboot.
- `busy` jobs, tasks and solo hold the VM.
- `Starts` is absent on older pools, which causes a KeyError and therefore a hold. That is bounded once B2 is fixed.
- A truly idle VM with a readable pool still stops after 10 minutes.
- Running the client as the user rather than as root is right.

---

# v2: revised packages (supersede everything above)

The sections above review the first packages (`rig-release/`, `burst-idle/`). The review that counts is below: `rig-window-v2/rig-window-236252c0a.patch` and `burst-idle-v2/`. All SHA256SUMS verify OK.

## Verdicts (v2)

| Change | Verdict |
| --- | --- |
| Runner, rig-window-v2 (main variant) | **Merge as is.** One low note (W1) is optional. |
| burst guard v2 | **Merge after fixes.** It can still bill without bound (G1–G3). The bound is proposed below. |

## Runner: rig-window-v2

**Applies:** `git apply --check` and the apply both pass on main 236252c0a.

**Changes from the first window patch** (v1 → v2 diff):
- launcher order is a running mete pool, then ripsaw, else a throw;
- a warning when Swarm runs inside a Ripsaw task;
- a `program stderr:` label in checkScript for exit 124.

`run`, `runMete` and the Ripsaw path are byte-identical to the first window patch. The Mac runs on that patch therefore still apply.

**The mete path is exactly the old behavior:**
- `runMete` matches old `run` except for its name and the `mete` → `scheduler` field rename.
- `meteLauncher`, `meteShares`, `buildWorkers`, `buildJobs`, the mete build and trig launchers, and checkScript's `cpus <= 1` choice under mete are all unchanged.
- I ran the old runner and the window runner against a recording `mete` fixture. The fixture logs the argv, then runs the command through `ripsaw run`, so the Mac load stayed pooled. Both runners did the same 50 jobs (cli probes plus runtime-raw-text). The recorded argv sets were identical:
  - `run -l rig:build -c 4 -m 16G --max 1 -t 30m`;
  - 26 × `rig:unit -t 5m -t Ns --expect 134 -m 4G`;
  - 23 × `rig:unit -t 5m -t Ns -m 4G`.
- Queue grace is still `seconds + 3600` under mete (`viaMete`).
- Wide CLI cases under mete still run unpooled, as before. That is pre-existing behavior.

**Ripsaw path on pop** (fresh login shell, `RIG_UNIT_LAUNCHER` unset, Swarm outside the pool, `-w 2`):
- probes, `cli.task_spread`, `runtime-raw-text` and `types-simd`: 212 jobs. Only the two probes meant to fail died:
  - the timeout probe: `timed out after 3s`;
  - the fake exit-124 probe: reported as a program exit.
- The 208 area jobs gave an identical `.swarm/done` set to the unpatched runner.
- No orphans and no `rig-run-*` files were left. Wide tasks were measured at 3.5–5 CPUs. The pool showed only `rig:build` and `rig:unit`.

**Launcher selection, checked without submitting work:**
- neither tool on PATH: throws, and swarm exits 1;
- mete installed with its pool stopped and no ripsaw: throws;
- `RIG_UNIT_LAUNCHER=` (empty): runs direct, the explicit opt-out;
- `RIPSAW_ACTIVE=1`: prints the one-line warning.

**W1. Low.** On pup or burst during the window, a mete pool that is installed but stopped now falls through to Ripsaw whenever a staged Ripsaw client is on PATH. The first window patch threw in that case.
- Ripsaw would then autostart a private, non-delegated pool. Every case would fail with no-swap's 125 or a refused `--memory-max`, so the failure is loud.
- Fix if wanted: throw when mete is installed and its pool is down, unless `RIG_UNIT_LAUNCHER` names Ripsaw.

## burst guard v2

**Question: can "holds while a service is live but its status is malformed" bill without bound? Yes.** The paths that hold forever:

**G1. High: live service, unusable status.**
- In `timer_sample`, `sample()` raises `ValueError`, `KeyError` or `TypeError` for:
  - pool and client version skew (any client-only upgrade);
  - `accounting` other than `cgroup-v2` (a cgroup fallback);
  - a missing `starts` field;
  - any schema change.
- Only `OSError` and `SubprocessError` reach the systemd fallback, so each of these exits 2 and holds on every tick.
- A hung pool behaves the same way: status times out, systemctl reports the unit active, and the helper raises `ValueError`.

**G2. High: services that are not confirmed stopped.** These also raise "uncertain" and hold forever:
- a crash-looping unit (`ActiveState=activating`, or auto-restart);
- a user manager that is not running (no linger), so `systemctl --user` fails;
- a unit not named exactly `ripsaw.service`, or one not enabled.

**G3. High (transition): any Ripsaw failure re-raises while `/usr/local/bin/mete` exists.** Installing v2 before the Ripsaw service runs therefore means burst never stops. Fix: during the transition, let the mete checks decide, and treat Ripsaw's "no running pool" as pool-idle. Also:
- verify mete's real path on burst; if it is not `/usr/local/bin/mete`, the mete checks are skipped silently;
- a missing `~/.mete/log` raises and holds.

**The bound (recommended).**
1. Add one cap that applies whatever the reason, including a live service with malformed status.
2. Gate the cap on structural evidence that does not need the client:
   - no process in any Ripsaw attempt cgroup: `find /sys/fs/cgroup -path '*/ripsaw-work-*/attempt-*/cgroup.procs' -exec cat {} + | grep -q .` must find nothing;
   - the CPU check is idle;
   - no logins;
   - no `pgrep` match.
3. Once the hold reaches **HOLD_MAX = 60 min** with that evidence:
   - log a warning (`Ripsaw status unusable N min, no attempts alive: treating pool as idle`);
   - return pool-idle;
   - the normal 10-minute IDLE window then follows.
4. The worst case is 70 billed minutes.
5. Any non-empty attempt cgroup, CPU activity, login or `pgrep` match resets both clocks. Real work, sleeping tasks included, therefore always holds.

Why this bound is safe:
- Queued work on a live but malformed pool, with no attempt alive and the CPU idle for an hour, cannot be making progress. A label or solo hold always has a live holder, and the cgroup check sees that holder.
- That leaves a broken pool, and stopping is right. The disk and the queue state on disk survive a GCP stop.

**On Codex's 3-hour cap:** it is acceptable only if it also covers G1–G3, that is, live services with unusable status and not just confirmed-empty state. Gate it on the cgroup evidence above. I prefer 60 minutes, because a 3-hour hold triples the worst-case bill for no added safety once the cgroup check exists. Also log the helper's exception text (B3 above still applies; `exc` is still unused).

**Still applies from the first review:** B4 (race at the final probe: small, and it fails loudly) and B5 (an empty or garbled `$STAMP` causes an immediate poweroff or an abort; pre-existing).

**Verified correct in v2:**
- the mete queue and log checks are kept;
- the offline path needs a separate 60 minutes, with a stable `StateChangeTimestamp` and no scheduler processes;
- an offline token's first appearance resets the idle clock;
- `IDLE=60` applies to both the threshold and the final recheck;
- `pgrep -x 'ripsaw|mete'` is anchored.

---

# v3: burst guard revision 3 (supersedes the guard v2 section)

`burst-idle-v3/`: all SHA256SUMS verify OK. This is a read-only review. I checked it against Ripsaw's source at ac455ac (wire.go, launch_linux.go, meter_linux.go).

**Verdict: merge after two small fixes (V1, V2).** Most of the v2 findings are now bounded. Two of the hold paths are still unbounded, and so is "evidence unreadable".

## The v2 cases, now

| v2 case | v3 | Bounded? |
| --- | --- | --- |
| G1: live pool, malformed status (version skew, cgroup fallback, missing `starts`, schema change) | `sample()` raises any ERRORS → `fallback` if `kernel_empty()` → 70 min | **Yes, but only if** the server's idle fd table matches the hard-coded layout (V3) |
| G1: hung pool | the status timeout leads to `fallback` | **Not always.** A server stuck in its handler keeps each accepted status connection open. The next sample then sees an extra socket, reads "busy", and holds forever (V1). |
| G2: crash-looping service | when no ripsaw process exists, `fallback` | **Not always.** If the pool answers between crashes, every restart gives a new PID, the token `idle:PID:starts` changes, and the clock resets. Restarts more often than every ~11 min hold forever (V4). |
| G2: no user manager / systemd | no systemd dependency now | Yes |
| G3: transition (mete present) | mete-only uses `legacy:<mtime>` with a 10-minute IDLE. Ripsaw installed but down gives `fallback`, 70 min. Missing directories and a missing log count as empty. | Yes |
| B3: silent helper | `report()` sends the type, message and stderr to the journal | Fixed |
| B5: corrupt stamp | regex plus a future-time reset | Fixed |
| B4: final-probe race | a second `pool_busy` right before poweroff | Narrowed. Residual risk accepted (it fails loudly). |

**A truly idle VM still stops:**
- With a healthy pool, the first tick stores the token, the next tick starts the stamp, and the VM powers off at about 11–12 minutes.
- On a mete-only host, the `legacy:` token is stable and the 10-minute IDLE applies.

## Findings

**V1. High: "holds if kernel evidence is unreadable or shows work" is unbounded.** Any of these holds forever:
- the helper exits 2 every tick (shell: "unknown, holding", which resets the clock). Causes include a persistent PermissionError in the walk of `/sys/fs/cgroup`, a missing `cgroup.controllers`, or an fd table it cannot read;
- `kernel_empty()` returns False every tick because of:
  - a stuck `ripsaw` client process, such as a `run` hung against a wedged pool after its ssh session died;
  - a connection leaked by a wedged server (see G1, hung pool);
  - an orphan in a leftover `ripsaw-work-*` subtree, such as a D-state or escaped process from a crashed manager.

That evidence cannot tell "work in progress" from "stuck forever". So add one absolute backstop that is reset only by a readable status, never by kernel evidence:

- `/run/burst-idle-unusable` records the first tick whose status was unusable: exit 2, `fallback`, or a kernel "busy" while status failed. The helper should print a distinct token (for example `held`) for that last case, so the shell can tell it from a healthy "busy".
- A readable status (`idle:`, `busy`, `legacy:`) deletes the file.
- After **3 h** unusable, ignore the cgroup and fd evidence and set IDLE=70 on the CPU, login and `pgrep` checks alone. Then stop with `logger -p user.warning "status unusable 3h: stopping despite kernel evidence <summary>"`.
- The worst case is about 4 h 10 min. Real CPU work and logins still hold the VM indefinitely.
- The tradeoff, for the owner: a job that sleeps for more than 3 h under a broken pool is killed, and the in-memory queue is lost. On a wedged pool that queue would be lost anyway.

**V2. Medium: transient races reset the 70-minute clock.**
- The server reads `/proc/stat` and `/proc/pressure/memory` every 100 ms, which briefly opens fds.
- `empty_manager()` can catch one of those fds, which reads as "busy". Its `readlink` can also fail on an fd that just closed, and `kernel_empty()`'s walk can fail on a cgroup that just vanished. Either failure exits 2.
- Any of these restarts the full 70 minutes.
- Fix: retry the fd and cgroup read once after about 200 ms, and treat only a repeated result as "busy" or "unknown".

**V3. Medium (verify before install): the fd fingerprint must match burst's real service.**
- `empty_manager()` hard-codes the lock path `~/.cache/ripsaw/pool.sock.lock` and exactly 4 descriptors (lock, listener, epoll, eventfd).
- If burst's unit sets `RIPSAW_HOME`, the lock path differs, and the helper's own `ripsaw status` would miss the pool too.
- A Go or Ripsaw upgrade that opens another fd (a pidfd, a PSI trigger, an inotify watch left open) has the same effect.
- In each case every fallback reads "busy". V1's backstop bounds that.
- Before install, as the user on burst: run `ls -l /proc/<server>/fd` at idle, and confirm the unit's environment has no `RIPSAW_HOME`.

**V4. Low: a crash loop with readable status in between** (see G2 above). Fix: when the new pool reports `starts == 0` and is empty, emit `idle:fresh` without the PID, so a restart that ran nothing does not reset the clock.

**Verified correct:**
- mete-only and mixed handling, with absent directories counted as empty;
- the mete log mtime token;
- `processes()` does not depend on D-Bus or systemd;
- detached jobs before admission are covered by the client and server descriptors (detach.go opens the files before the reply);
- `IDLE=70` applies to both final checks;
- shell quoting is clean, and `set -e` is inert inside `pool_busy`, where every failure is handled explicitly.
