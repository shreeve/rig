# Item 1 checkpoint: rejections beyond the 256 (2026-12-16)

The fix: branch missing-marks, uncommitted views.zig, local only. Push held.
Rule on (the default), test/views full set, 300,907 programs: exactly 256 newly rejected, all in class2-388.tsv, 0 others, 0 crashes.
The 0.7.4 projection corpus (100,247 programs): 75 newly rejected, every one wanting MARK by the corpus's own labels (`find` over a write-view parameter, field, or self). 0 that want OK.
New rejections with the rule on: std 0, docs' examples 0 (core suite), examples/ 0, bench/ 0, Trig 158ae827 0, loco cefee14 0.

## 1. Three hand tests in test/rig/ownership-names.rig.test (shapes A and B)

"names h98e s1_find", "s2_call", "s2_fld". The file records the 0.7.2 review's hand programs as main gives them. The review's verdict line on each is `# mark`, but main accepted them, so they are stored as `test` cases.

```rig
xs = List[String]()
!xs.push(mk())
k: ?String = "q"
if xs.find(|q| q.len > 2) as v
  k = v
```
Error: "`v` is for use: the `as` that binds it reads `xs` with no `?`; to keep it in `k`, write `?v`, or `?xs.find(|q| q.len > 2) as v`". Fix: `k = ?v`.

s2_call is `match pass(xs)[0]` / `v => k = v`, offering `?v` or `match ?pass(xs)[0]`. s2_fld is `match passp(p).name`, the same.

Counts: std 0, docs 0, bench 0, Trig 0, loco 0, test/views 0 (these are hand tests, not corpus rows).

Default: turn the three into `fail` cases with these messages. They are the shapes of the 256, and the review's own verdict says they need the mark.

## 2. Siblings of D: a header over a name that owns what its own header took

```rig
if mko() as v0            # mko() -> String?
  match v0
    "" => print("e")
    v1 =>
      k = tail(v1)        # also: j = work(tail(v1))&
```
```rig
while !xs.pop() as v
  match v
    "" => print("e")
    w => k = w
```
Errors:
- "`v1` is for use: the `match` that binds it reads `v0` with no `?`; to keep it in `k`, write `?v1`, or `match ?v0`"
- "`w` is for use: the `match` that binds it reads `v` with no `?`; to keep it in `k`, write `?w`, or `match ?v`"

Fix: `?v1` / `?w`. Main already rejects the same shape over a plain local (`s = mk()` / `match s` / `w => k = w`).

Counts: std 0, docs 0, bench 0, Trig 0, loco 0, test/views 0 (the corpus's 2 D rows are in the 256).

Default: keep them rejected, as CORE §2 says, with tests (added) and a line in MIGRATING.

## 3. RIG_PROJECTION=0 only

With the rule off the fix rejects all 388 (allowed), and also these.

### 3a. test/views: 47 rows
`vw = ?xs` / `if vw[0..].find(f) as v` / `k = v`.
- Error: "`v` is for use: the `as` that binds it reads `vw[0..]` with no `?`; to keep it in `k`, write `?v`, or `?vw[0..].find(f) as v`".
- With the rule off, main already rejects `for v in vw[0..]` / `k = v` the same way.

### 3b. Trig: 1 site
src/module/resolver.rig:950, `if cache.entry(info.index).contents as c` / `return c`, with `cache: ?InfoCache`.
- Error: "`c` is for use: the `as` that binds it reads `cache.entry(info.index).contents` with no `?`; to keep it in the value returned, write `?c`, or `?cache.entry(info.index).contents as c`".
- This is the rule-off form of B over a read view (like the 43 cview rows).
- Trig's checks fail with the rule off: main.rig and 11 modules' `rig check --tests`. All of those failures come from this one line.

### 3c. Elsewhere with the rule off
- std, examples/ and bench/: 0.
- loco: 0.
- Docs' examples: 0. The rule-off `swarm test/rig.rip doc` gives the same 7 failures on main and on the fix (CORE L446/L464/L1362, SPEC L4370/L8946, learn/02 L199, learn/07 L203). Those come from 0.7.4's projection docs and Copy-bound wording with the switch off, not from this fix.

Default: allow. These are the rule-off forms of A and B, and the switch goes later in 0.7.5. If Trig must check with the rule off until then, marking resolver.rig:950 with `?c` is valid either way.

Every new `?` is explained by teaching sentence 2. No CORE wording, new name, or new rule is needed.
