# Questions on [PROJECTION-spec.md](PROJECTION-spec.md) (the safety review, 2026-12-14)

Each item: what is unclear or looks unsound, the example that shows it, what v0.7.2 does, and the verdict the corpus assumes
until the lead rules (rows carry `q: "Qn"`). Ordered by risk.

## Q0. Not a question: v0.7.2 reads freed memory through a `?T` result of a made value, the class the rule widens

v0.7.2 accepts these, and RIG_SANITIZE=1 aborts them (signal 6); `--release` prints garbage (traps `uaf_*`, rows
`path.mres:mth:*`, `path.mres:mget:*`, `path.mpas:mth:*`):

```rig
k = first(mkrs(?t)).inn.nam()              # a method through a field of a `?R` result of a made List
k = first(mkrs(?t)).m.get(1) ?? "none"     # Map.get, the same
k = ?first(mkrs(?t)).m.get(1) ?? "none"    # with the `?` written
k = ?pass(mkr("a", ?t)).inn.nam()          # `pass(r: ?R) -> ?R`
!l.push(first(mkrs(?t)).inn.nam())
```

while `k = mkr(?t).inn.nam()` and `k = ?pass(mkr(?t)).name` are rejected ("a view of the temporary `mkr(?t)` outlives its
statement"). A method's or Map.get's result through a call's `?T` result loses the made value's loan. The rule makes a `?T` result
"an existing read view" and every path from it a view, so this is the class it widens; spec item 5 assumes the `?` forms are
judged right today, and here they are not. Recommendation: fix this in 0.7.3's follow-ups before the projection is built, and
keep these rows in the permanent generated tests.

## Q1. A `?T` result of a call given an owner bare is "an existing read view": that drops the owner's `?` (unsound spelling)

The spec lists "a `?T` result of a call" among read views, and says a path from one is a view. With `rs: List[R]` a local owner:

```rig
k = first(rs)          # v0.7.2: error, "`first(rs)` keeps a view of `rs` while `k` lives; write `first(?rs)`"
k = first(rs).name     # the rule as written: `?first(rs).name`, which v0.7.2 ACCEPTS: no `?` anywhere near `rs`
```

So adding `.name` removes the need for the `?` that keeping the call's whole result takes. That contradicts "What does not change" 1
("From an owner, keeping a view still takes a `?`"). The same holds for `pass(rr).name`, `for x in first(rs).xs`, and B+'s
`match pass_t(t)` (B+ treats that subject as an owner read with no `?`).

The corpus assumes: a call's result is an existing read view only when each argument its result may view is one (or is written
with `?`). `first(rs).name` stays MARK, offering `first(?rs).name`. Rows: `path.ocall:*`, `path.opass:*`, `hdr.ocall:*`, traps
`o_call_bare`, `o_pass_bare`, `o_hdr_call`.

Related, today: `k = ?first(rs).name` is accepted (trap `o_call_q_outer`, output `r0!`). The `?` is written, but on the far end of
the path, not on the owner. Is that intended? If yes, Q1's answer may be "the rule as written", but the teaching rule ("write `?` to
keep a view of an owner") would then be false for calls.

## Q2. A read view found part-way along a path from an owner or a write view

`obj W  r: ?R`. With `w = W(r: ?rr)` (an owner holding a view), `vs: List[?R]` (an element that is a view), or `w: !W`:

```rig
k = w.r.name        # does the path "start at" the existing view `w.r`?
k = vs[0].name
fun f(w: !W) -> ?String
  w.r.name
```

The spec's starts are all roots (a parameter, `@`, a name, a header's name, a call's result, "an element or payload found in
one"). B+ clarification 5 says `?x.f` where `f` is a read view forwards that view. The corpus assumes yes, these are views (the
loans are the field's: re-pointing `w` or clearing `vs` is fine, changing `rr` is not). Rows `path.vfld:*`, `path.velt:*`, traps
`vfld_*`, `velt_*`, `w_holder_of_view`. Note that v0.7.2 already accepts some of these bare (Q9's list includes
`tail(vs[0].m.get(1) ?? "none")`).

## Q3. A local handle (`s = *mki()`, or `*w as h`) as a start

"A `*T` or `^T` on the path is read through" and CORE says handles only read, so one may read `s.name` as projected. The corpus
assumes no: a handle is not a read view, and `k = s.name` stays an error (today: "`s.name` owns a `String`, which can't be copied by
`=`: write `+s.name` ... or `?s.name`"). Traps `handle_local`, `weak_upgrade`, rows `path.hnd:*`.

## Q4. `?.` and `??` on an owned optional field have no legal `?` form today

The spec lists "an optional's value (`?.`, `??` with a view fallback, ...)" as steps, and item 7 says the rule applies "wherever `?`
on that place is legal today". With `o: String?`, `oi: In?` fields of `r: ?R`, v0.7.2 rejects:

```rig
?r.o ?? "none"      # "a view cannot give up the resource inside it; make a view of the value inside with `if ?r.o as value`"
k = ?r.o            # accepted: `(?String)?`; then `k ?? "none"` is rejected the same way
?r.oi?.name         # "cannot make a view of `r.oi?`: ... unwrap it in a header: `if ?r.oi as x`"
r.o ?? "none"       # "type mismatch: expected `?String`, got `String`"
```

Only `??` after a call works (`r.m.get(1) ?? "none"`). Does the rule make `r.o ?? "none"` and `r.oi?.name` legal (new forms, with no
`?` twin to compare Zig against), or do they stay errors? The corpus gives these rows REF (`path.*:oq`, `path.*:oiq`).

## Q5. "A path through a Cell": is an object holding a Cell one?

CORE calls any value holding a Cell a *cell*. With `obj CS  c: Cell[Int]  name: String` behind `*`:

```rig
fun f(s: ?CS) -> ?String
  s.name            # through a cell object, not into the Cell
```

`?s.name` is legal today, and `name` never changes (only the Cell does, by its calls). A Cell's own value is reached only by calls, so
"the rule never reaches inside one" is true of any reading. The corpus assumes the rule applies to the other fields (traps
`cell_obj_field`, `cell_obj_self`, `cell_handle_reassign`). If "Cell" means *cell*, those want MARK.

## Q6. Objects holding views, and read view fields: "plain data is copied, as today", but today's copy keeps the holder limited

`H(hv: ?String)` is plain data by CORE §1 (a view copies), so `h = r.h` and `k = r.hv` copy. CORE sentence 7: "A view reached through
a read view that a value holds counts as that view, not as a view of the holder." But v0.7.2 rejects:

```rig
r = ?rr
k = r.hv            # a copy of a view of t
rr = mkr("b", ?t)   # "cannot reassign `rr` while a read view of it is still in use"
print(k)
```

Which does the builder match: today's verdict (what the corpus assumes: REF for `chg` rows of `hv`, `hvs`, `hhv`, `h`) or CORE's?
Trap `vfield_copy`.

## Q7. Generic `?T` at a plain T, and at a view T

"A view of an `Int` is a `?Int`" and "where T is plain, a `?T` copies out as today". Today a call's `?Int` result is copied out at
the call: `x = get(?b)` then `b.value = 5` is accepted and prints the old value (trap `gen_int_view`, output `7 5`). So `x` is an
`Int`, not a `?Int`. But a `?Pt` result (a plain object) is not copied out: `k = f(?rr)` with `f -> ?Pt`, then `rr = ...`, is
rejected ("cannot reassign `rr` while a read view of it is still in use"), and so is `gen.ret:Pt:chg`. So at the call site a generic
`?T` result is a copy at `T = Int` and a view at `T = Pt`. The corpus follows v0.7.2 (Int: OK, Pt: OWN). Is that the rule the spec
means by "a `?T` copies out as today"?

At `T = ?String` (`Box(value: ?t)`): is `get(?b)` a `??String` view of `b`, or the forwarded view of `t`? Re-pointing `b` while the
result is used separates them (trap `gen_view_T_repoint`, REF).

## Q8. List literals are arrays

The spec says `[p.name]` is a `List[?String]`. In 0.7.2 `[...]` is an array: `[?r.name]` is a `[1]?String`, `l: List[?String] =
[?r.name]` is a type error, and `List[?String]([?r.name])` is rejected ("`List(...)` copies plain data, and `?String` holds a view").
The corpus tests arrays (`arr` keeps, trap `list_literal`). The wording should say array.

## Q9. Calls on and with a projected place are not in the list of steps

The steps are a field, an index, a slice, an optional's value, a payload, an element. Not listed: `r.name.trim()`, `r.inn.nam()`,
`nm(r.inn)`, `tail(r.name)`, `r.m.get(1)`. By "for such a place `x`, `x` means exactly `?x`", the place `r.inn` in `nm(r.inn)` is
`?r.inn`, so `k = nm(r.inn)` keeps bare. The corpus assumes so (paths `trim`, `mth`, `nmc`, `tlc`, `mget`).

Interaction with the 0.7.3 follow-up "345 programs where a mark should be asked for and isn't": v0.7.2 already accepts several of
these bare, with no mark, from read views AND from write views and owners (`H(hv: r.m.get(1) ?? "none")` with `r` a `match !e`
payload). The follow-up makes the write-view and owner ones errors; the projection makes the read-view ones right. The builder should
land the follow-up first, or the corpus's MARK rows for write views and owners will show as "no mark asked for" (class 2) on a build
that has only the projection.

## Q10. Which fix the error offers for a part of a header's name over an owner

B+ offered only the keep's `?` for `for p in ps` / `k = p.name` (`?p.name`), since a header's `?` was not enough for an owned part
(B+ class 8). Under the rule `for p in ?ps` is enough (`p` is a view, `p.name` one). Should the message now offer the header's `?`
too? The spec's "Errors" covers only the `?@` -> `!@` change.

## Q11. Owner types expected: today's message for the bare form offers a `?`

Spec item 6: the error offers `+p.name`, not a `?`. Today `s: String = v.name` may say "write `+v.name` to clone it or `?v.name` to
view it" (the untyped binding's message), and `s: String = ?v.name` says "write `String(?v.name)` to copy it". Rows `*:oasg:*`,
`*:ofld:*`, `*:opsh:*`, `*:oeat:*`, `*:oret:*` carry `fix` = `+E` and `nofix` = `` `?E` ``. On v0.7.2, of the bare `oasg` rows
(`s: String = r.name`), 245 of 392 messages offer `?r.name` ("write `+r.name` to clone it or `?r.name` to view it"), as do 56
`ofld` and 55 `oret` rows; `oeat` and `opsh` never do. So the spec's message is a change, not today's text.

## Q12. A clone of a text slice

Today `+r.name[1..]` is rejected ("a slice of a String views it; write `?r.name[1..]`"), so `+?r.name[1..]` is the spelling. Under
the rule `+r.name[1..]` from a read view is fine, while `+rr.name[1..]` from an owner still takes a `?` although a clone keeps
nothing. Not unsound; an inconsistency the rule makes visible (rows `path.*:nsl:cln`, `xisl:cln`).

## Q13. `?` twins that v0.7.2 rejects for other reasons (they test nothing; see REPORT.md, "dropped pairs")

- A header over a path from a `?T` call result: `for v in ?first(rs).xs[0..]` ("the loop would walk the temporary `first(rs)` after
  its header drops it"), `if ?first(rs).xs.find(...) as v` ("this header binds a copy of its subject").
- `?pass(r).name[1..]` kept: "a view reached through `pass(r)` outlives its statement, which holds `pass(r)`, itself a view".
- `for v in ?r.ins` with `r` a loop name over a view, pushing `v` into a List declared outside: "`r` is dropped here ... while a
  read view of it is still in use": `?r.ins` counts as a view of the name `r`, not as `r`'s view.

Each is a `?T` value treated as an owner. Under the rule these bare forms get the same (wrong) verdict. Are they bugs to fix first?

## Q14. Missing marks today, and which build the MARK rows are judged on

607 rows want MARK under today's rule and v0.7.2 accepts them (no `?` asked): 399 from read-view starts (the rule makes them right:
`if r.xs.find(...) as v` / `k = v`, `H(hv: r.m.get(1) ?? "none")`, `tail(pass(r).inn.nam())`), and 208 from owners and write
views, where the rule still wants MARK (`for r in !rs` / `H(hv: r.m.get(1) ?? "none")`; `if w.xs.find(...) as v` with `w: !R`;
`first(rs).m.get(1)`). These are the 0.7.3 follow-up "(1) programs where a mark should be asked for and isn't". Should the
projection build include that fix? If not, its judge run shows those 208 as class 2.

## Pairs that test nothing (counted, dropped)

547 equivalent pairs (905 rows, `drop` set in final.jsonl) have a `?` twin v0.7.2 rejects for another reason: 352 from the B+ corpus
(list patterns over a made slice, "a view of `v0` does not outlive the `match` that reads `?vw[0..]`"; 0.7.2's new lints in
twins.py's `R`), 88 path, 88 header and 19 generic rows (Q13's classes: a `?T` call result treated as an owner;
`?T`-typed `for` names; `?b.vs[0..]` returned from a generic body, "a slice of an array or List views it").
