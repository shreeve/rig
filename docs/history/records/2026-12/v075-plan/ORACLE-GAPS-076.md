# The oracle's open gaps, for 0.7.6

views-full at views-both with #1549 merged (a7a2cc8f8, 2026-12-18, 256 of 256
shards) compared Rig with the independent checker (rig-oracle) both ways for
the first time. Rig accepted nothing the oracle rejects. Of the 2,439 rows the
oracle accepts and Rig rejects, 563 are rows the generator wants rejected (OWN)
and Rig rejects correctly: the oracle misses a real violation. They are listed
in test/views/known.txt as `ostrict ID main  # ostrict-oracle-open`.

**The risk for 0.7.5:** in these families the oracle cannot catch a Rig hole.
A future change that made Rig accept one of these programs would pass the
oracle; only views.py's own wants (classes 1 and 1b, which it refuses) would
catch it.

Each was checked by script, not by family name: every one of the 563 wants
OWN in views.py's rows file, and none has a class-3 line.

| Family | Rows | What the oracle misses |
|---|---:|---|
| `fd:sview` and its `fd/…` variants | 198 | a view through `find(|q| …)`'s result in an `if … as` header |
| `pd:sview` and variants | 158 | the same, kept past the drop of the place |
| `rv:sview` and variants | 112 | a view through `reverse()` in a `for` subject |
| `rs:held` and variants | 47 | a write view kept as a read view, matched with a rest pattern |
| `rs:cview` | 16 | a `match` on a call given a read view, its rest bound and kept |
| `lp:call` (`lp/rs/mw.idx:call`) | 15 | nested `match`es on a call's result, the innermost kept |
| `rs:call` | 9 | a `match` on a call given the place itself (`pass_xs(xs)`) |
| `mi:view` (`mi/mw.val:view`) | 8 | a Map's `value` reached in a `for` over a read view |

## One example each (Rig's error in brackets)

```rig
# fd:sview:call:asg:chg:--  [cannot change `xs` while a read view of it is still in use]
xs = mkxs()
vw = ?xs
if vw[0..].find(|q| q.len > 2) as v0
  keep = tail(v0)
chg_xs(!xs)
use_text(keep)

# pd:sview:call:asg:drop:--  [`ps` is dropped here … while a read view of it is still in use]
keep: ?String = "none"
if yes()
  ps = mkps()
  vw = ?ps
  if vw[0..].find(|q| q.n > 2) as v0
    keep = nm(v0)
use_text(keep)

# rv:sview:call:asg:chg:--  [cannot change `xs` …]
xs = mkxs()
vw = ?xs
keep: ?String = "none"
for v0 in vw[0..].reverse()
  keep = tail(v0)
chg_xs(!xs)
use_text(keep)

# rs:held:idx:asg:drop:-?  [`xs` is dropped here …; a write view kept as a read view]
if yes()
  xs = mkxs()
  hw = !xs
  match hw
    [_, ..v0] =>
      keep = ?v0[0]
    _ => print("other")
use_text(keep)

# rs:cview:idx:ctr:re:--  [cannot reassign `xs` …]
xs = mkxs()
vw = ?xs
hh = H_text(hv: "none")
match pass_xs(vw)
  [_, ..v0] =>
    hh = H_text(hv: v0[0])
  _ => print("other")
xs = mkxs()
use_text(hh.hv)

# lp/rs/mw.idx:call:sl:val:mv:---?  [cannot move `xss` …]
xss = mkxss()
keep = match pass_xss(xss)
  [v0, ..] =>
    match v0
      [_, ..v1] =>
        match v1[0]
          "" => "none"
          v2 =>
            ?v2[1..]
      _ => "none"
  _ => "none"
eat_xss(<xss)
use_text(keep)

# rs:call:idx:fld:mv:-?  [cannot move `xs` …]
xs = mkxs()
hh = H_text(hv: "none")
match pass_xs(xs)
  [_, ..v0] =>
    hh.hv = ?v0[0]
  _ => print("other")
eat_xs(<xs)
use_text(hh.hv)

# mi/mw.val:view:sl:psh:mv:---  [cannot move `m` …]
m = mkm()
vw = ?m
l = List[?String]()
for v0 in vw
  match v0.value
    "" => print("e")
    v1 =>
      !l.push(v1[1..])
eat_m(<m)
for q in l
  use_text(q)
```

`test/views/views.py --set full --show ID` prints any row in full, with its
helpers. The fix belongs in the oracle (test/oracle, `tools/rig-oracle`),
one family at a time with its failing case first, as #1549 did for B1–B3 and
B8; each fixed row's `ostrict` line then comes out of known.txt.

## The rest of the 2,439

- 1,056 `ostrict-loop-rule`: a change to the walked place before `break` or
  `return`. Rig keeps the place read-only for the whole loop (CORE §2, the
  owner's decision 8 of 2026-12-17); the oracle frees it at its last use.
  All want REF.
- 820 `rig-known-limit`: Rig over-rejects (the generator wants OK, and the
  oracle agrees). Each row's class-3 line is already in the 0.7.4 baseline:
  for 0.7.6 (§9).
- 6 B5 rows (`part.get`, `part.vals`), which #1550 fixes in Rig.

## Also for 0.7.6, found during 0.7.5

- **The oracle's named rest** (#1552): a header's named rest (`[v0, ..r]`)
  still un-points the header's loans as a whole, so the oracle is too strict
  there. A rest needs a loan of its own. (#1552 fixed the nameless `..`,
  which #1549 had un-pointed too.)
- **A gap in the oracle, our independent net: what is reached through a
  held write view** (found in #1568's review, fixed in #1568). Rig is right
  on these shapes, so programs are safe today, but the oracle could not
  have caught a Rig regression on them. Through `hw = !xs`, a named rest
  (`match ?hw` with `[_, ..r] => keep = ?r[0]`), a slice (`y = ?hw[0..2]`;
  `keep = ?y[0]`) or a table walk (`for e in ?w.m`) gave what it reached a
  read loan, or no loan, on `xs`; the step into an element dropped `hw`'s
  write loan. So the oracle accepted reading `xs` while `keep` lived.
  Core s7 says such a view counts as a view of `hw`, which keeps `hw`, and
  its write loan on `xs`, live. Cases: `j_rest_kept_read`,
  `i_write_rest_kept_read`, `j_slice_kept_read`, `g_walk_then_read`, and
  `w_drop`, `w_change`, `w_find` (test/rig/ownership-reached-views and
  ownership-slice). The oracle at #1566 rejected the two rest shapes; the
  slice and the walk shapes were never rejected. The same gap held for a
  plain call's result (`keep = first(?hw)`, `?hw.top()`,
  `pass_s(?hw[0])`, then `print(xs.len)`): the oracle made every call's
  result a read view, which CORE's read-result rule allows only for a
  write view passed to the call (`firstw(!xs)`), not for one reached
  through the held binding. Closed in the PR after #1568: such a result
  gets a write loan of its own (`heldLoans`). Cases: `c_first_read`,
  `c_method_read`, `c_pass_read`; `c_made_write` and `c_task_copy` (an
  Int copied out of `?hw` into a task) stay accepted.
- **LSP and `rig check` disagree on a message that quotes code across
  lines** (#1553, with §8 diagnostics): the server publishes the whole
  multi-line text, `rig check` prints its first line.
  `LSP_CHECK_FULL=1` fails on two programs:
  - `concurrency/actor_closure_literal_in_a_task_call`, 14:18: "an actor
    runs its methods on a task of its own, and `|!total, x|…", where the
    server adds the closure's body.
  - `ownership/M1: a block catch |e|…`, 13:7: "`find(rs, i) catch |e|…",
    where the server adds the block before "would copy out …".

## Found during 0.7.6

- **The oracle abstains on a view of a `??` over a scalar optional** (PR A,
  #1567): CORE §4's QINT reject example, `k = ?(oi ?? 0)` then `oi = 5`
  while `k` is used, is rejected by Rig but not decided by the oracle, so
  nothing independent checks that loan. The oracle should model a read
  view of an optional's value, or of a literal fallback, as a loan on the
  whole optional, as the compiler does, and then list the example in
  `test/oracle/rejections`.
- **The oracle abstains on a kept `?o?`** (PR A, #1567): ownership-misc-1's
  "a view of what an optional unwraps", accepted by Rig per CORE sentence 4
  and §3, gets "a view of a branching value (planned)" from the oracle, so
  nothing independent checks that loan. The oracle should model a read view
  of an optional's value through `?`, as it should for QINT above.
