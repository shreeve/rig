# Review: generic-opt (0.7.4 item 3), head 2545eb23b

Reviewer: independent, 2026-12-15. Base for comparison: release-0.7.3 `bin/rig`.
Probes: probes/genopt/ (p01–p32, each `.rig` with its expected `.out`; `report.txt` is the grid;
`res/` holds every run's output). Each probe was checked, then run seven ways through mete:
new debug+RIG_SANITIZE=1, new --release, old debug+sanitize, old --release, and new/old under
RIG_STRICT_OPTIONALS=1 (debug+sanitize).

Verdict: NOT CLEAR. Two findings, one of them a build regression from main.

## Finding 1 (HIGH): returning a name held by pointer into a generic `(?T)?` no longer builds

A name that holds a generic element by pointer, returned where a `(?T)?` goes, is now packed
as the raw pointer. Main wrapped it in `rig.readView(..)`. The Zig fails to build wherever
`ReadView(T)` is a copy: Int, enums, one-word objects, and String (`[]const u8`). Main
built and ran these programs correctly. Release, debug and strict all fail.

p30 (minimal):

    fun view[T](o: ?T?) -> (?T)? from o
      if o as v
        return v
      none
    sub main()
      i: Int? = 12
      print(view(?i) ?? 0)

New: `expected type '?i64', found '*const i64'` at `return rig.pack(rig.Opt(rig.ReadView(T)), v);`.
Main: `return rig.readView(v);`, prints 12.

p31 is the common form, a generic find over a List:

    fun first_big[T](xs: ?List[T], key: ?fun(?T) -> Int) -> (?T)? from xs
      for x in xs
        if key(x) > 5
          return x
      none

New: `expected type '?W', found '*W'`. Main prints right.

The returned name is bound by pointer: `for |*x|`, or `someViewedPtr` from `if o as v` over
a `?T?`. A name bound by value is fine: `if m.get(k) as v` / `return v` passes (p32).
Likely cause: the pack path the change added. That is `emitLift`/`openPacks`, reached now that
`yieldsPointer` returns false for a routed optional, or the new `.lift` want_ptr arm. Either
way it emits the name's pointer without the `rig.readView` that the generic-view coercion
writes. Fix it first with p30/p31 as the failing case (each read at Int, W and String).

## Finding 2 (MEDIUM, strict-optionals mode only): `(?V)?` at `V = W?` (W one-word)

Under RIG_STRICT_OPTIONALS=1, a Map whose value is the optional of a one-word object no
longer builds when read through `get`. p12, p29:

    obj W
      n: Int
    fun look2[K, V](m: ?Map[K, V?], k: ?K) -> (?V?)? from m
      m.get(k)        # or concrete: m = Map[Int, W?](); show(m.get(1)) with show(o: (?W?)?)

`expected '?Strict(W)', found 'Strict(Strict(W))'`. Cause: `ReadView(Strict(W))` is the
Strict struct itself, since its payload copies, and `rig.Opt` of a Strict struct is another
Strict. The concrete and partly-generic `(?X?)?` stays the plain `?ReadView(Opt(X))` (sema
routes only `read_view` of a bare type_var or of a word object). So the table's
`get`, now `Opt(ReadView(V))`, disagrees with its callers. Main and non-strict builds are
fine. This matters only if a strict-mode job runs such programs. The fix: either `Opt`
leaves a Strict payload alone when it is reached through a view, or sema routes `read_view`
of an optional whose payload routes.

## Correctness grid (32 probes)

Probes p01–p29, p32: every run gives the expected output in new debug+sanitize, new
--release and new strict. The exceptions are p12 and p29 under strict (Finding 2). Every
program main built gives the same output on the branch. One program fails on main and is
fixed here: p14, `catch none` over `((?W)?)!E`, where main reports "incompatible types ?W and
WordOpt(W)".

The probes cover these T: one-word objects (Int; I32×2; U8; a Trig-like NodeRef with U32×2,
as both key and value); niche objects (a String field; Bool+Int); a named-none U32 object;
Int, String, a plain enum, a payload enum, `*Cell[Int]`, `^W`, List[Int]; `Int?`, `W?`,
`B?`, `(B?)?`, `Bool?`, `Color?`, `Node?`; a Map of Maps, `Pair[A, B]`, and a generic Cache
object. They are used through `if … as`, `??` (with chained optional fallbacks), `?` (early
none), ternary `as`, `match` on the value taken out, `catch none`, `for` over
`values()`/`keys()`, `while … as`, `edit` then `get`, and results returned from generic
functions. The tables covered are Map, HashMap and shared.Map.

## Completeness (hand-written Zig)

The only hand-written Zig behind a built-in or `extern zig` `(?T)?` of a type parameter is
the table `get` in ordered.zig and unordered.zig (resolve.zig `opt_read_v`) and the std
`shared.find`. All three are fixed. Other places I checked:
- Every other runtime or std function that gives a generic optional already returns
  `Opt(..)`: ordered/unordered `replace` and `take`, runtime `elementAt`, `listPop`,
  `listGet`, Deque `get`/`pop`/`shift`, the iterators' `next`, `enumFromInt`, table
  `slotOf`, and tasks `pollValue`. `edit` returns `?ValPtr`, a write view, which is not
  routed. `enumFromText` returns `?E` for a plain enum, which `Opt` leaves as Zig's own.
- No `?ReadView`/`?rt.ReadView`/`?rig.ReadView` is left in src/ or std/ (grep).
- No `.zig` file in examples/, bench/, test/ or tools/ uses ReadView. Among the `extern zig`
  declarations, only test/cli/std_premise.sh has a generic `(?V)?`, and it only checks;
  it builds no Zig.
- The Rig prelude iterators (Keys/Values/HashKeys/HashValues `next -> (?K)?`) are emitted
  Rig code, not hand-written, and p21 builds and runs them at a one-word key.

Nothing is missed. Finding 1 is in emit, not hand-written Zig.

## Representation (niche objects)

`Opt(ReadView(V))` is never a niche struct at an object. `ReadView` copies only objects
with no niche: word-sized objects are packed, or have only integer fields, and payload
enums and objects with any pointer or Bool field are viewed by address. So at an object
with a niche, `get` gives `?*const V`, the pointer optional with none at address 0. That is
the same Zig type as on main. The builder's note ("the niche optional") means this pointer
optional, not `Niche(V)`. Run checks, all correct in debug+sanitize, release and strict:
- p22: `Map[Int, Node?]` (named none `id == 0`). It keeps missing, stored none, `Node(id: 1)`
  and `Node(id: 0xFFFFFFFF)` apart, and `HashMap[Int, Node]` keeps the all-ones id apart from
  a miss.
- p23: `Bool?`, `Color?` (enum niche at the top tag), `B?` (Bool niche) and `(B?)?`. Each
  keeps missing, stored none, inner none and values at the edge apart.
- p27: a NodeRef value of all ones and one of all zeros, both told apart from a miss.
- p11, p12, p29: the three states of `Int?`, `W?`, `N?` and `Color?`.

## Housekeeping

The worktree rev-genopt was built through mete. Its .zig-cache is deleted and the worktree
is removed. Burst was not used. The probes' built programs (out/, 2.7 GB) are deleted, and
their sources, expected outputs and run outputs are kept.

# Round 2: head bfa36c722 (fixes 124229d0b emit, bfa36c722 sema)

Verdict: CLEAR.

## 1. My grid against the new head

I reran p01–p32 in all seven modes (new debug+sanitize, --release and strict; 0.7.3 debug,
release and strict). Every program prints the expected output on the new head, strict
included. p12, p29 and p30/p31 now pass. Every program main built prints the same. p14
fails on main and is fixed here. Results are in probes/genopt/report2.txt.

## 2. Trying to break the class (probes/genopt2, q01–q09)

These probes cover:
- q01: `match` arm values and ternaries.
- q02: `catch` and `??` fallbacks.
- q03: a generic calling a generic, three deep.
- q04: closures returning a pointer-held element, and closures given one.
- q05: concrete `(?X?)?` (now routed) at N, W and a payload enum, through locals, returns,
  `??` and `match`.
- q06: task results.
- q07: object, List and Map literals and default arguments.
- q08: a generic object with `(?T)?` fields.
- q09: concrete `(?W?)?`/`(?N?)?` through `catch` in match arms, closures, and a generic
  `(?T?)?` from a List walked by pointer.

Each one checks, builds and prints right in all seven modes on the head. q04 fails on main
and is fixed here. I also built them with only the emit fix reverted: q04, q06 and q07 then
fail, so those three do reach the fixed path. The rest take views through `?x`, a path that
already worked.

Some positions the checker rejects before emit, so they cannot reach it:
- `return x` in a ternary or `match` arm needs `?x`.
- A default argument must be a literal.
- A `(?T)?` passed to a generic needs `from` on its result.

These are not findings.

## 3. Do the new tests test what they claim?

I built two compilers, each with one fix reverted (`git apply -R` of that file's
2545eb23b..bfa36c722 hunk). Then I extracted all 34 cases of
test/rig/emit-generic-optional.rig.test and ran each in debug+sanitize and strict
(probes/genopt2/revert-report.txt):
- Emit fix reverted: class "a view held by pointer…", p16, p30 and p31 fail (exit 125) in
  debug and strict.
- Sema fix reverted: class "a generic and a concrete view of an optional from a table",
  p12 and p29 fail, under strict only. So the sema fix is guarded by
  test/cli/genopt_strict.sh alone. That is what it claims to do. Its batch build of all 34
  cases under strict would fail at the first of these.
- Head: all 34 pass in both modes.

I did not run genopt_strict.sh through the suite runner. My check that it would fail rests
on its expect_rc of the strict batch build.

The worktree rev-genopt2 and its .zig-cache are removed, along with the probe build outputs
(6.7 GB) and the three compilers. Burst was not used.
