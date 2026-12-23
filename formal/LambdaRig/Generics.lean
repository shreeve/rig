/-
λRig: generic bodies, checked once and at each instance.

`check` (Check.lean) has one owner, a box holding an Int: no object, no
`drop` body, no store into a holder, so no value of a type parameter's
could keep a view that a body does not see. This file has the smallest
language in which generic bodies can go wrong: objects with `drop`
bodies, calls that keep a view in a holder, parts taken out of a holder,
moves, `$plain(T)`, and an iterator whose items may view it.

What the checker needs of a type is its `Facts`. `walk Φ` checks a body,
and of a type parameter it asks `Φ` and nothing else. `Runs` is what the
body can do, for every choice its conditions and calls make; its end
`none` is a fault: a dead view read, or a value used that is not there.

The results:

1. `instance_verdict`: the walk with an instance's real facts gives what
   the walk of the body with its types written out gives. Soundness needs
   one direction only, that an instance the walk accepts is one whose
   written-out body it accepts, and the compiler promises only that: it
   may refuse a generic body whose written-out twin it accepts, since it
   never asks whether an instance's `T` copies.
2. `all_true_accepts`: a body accepted with every fact true is accepted
   at every instance's real facts, so one walk serves for all. It rests
   on `walk_mono`: a yes adds loans, reads, or code to walk, and takes
   none away. It needs every type to be plain data or not (`sided`): were
   both sides of an `if $plain(T)` left out, the walk would be of neither.
3. `facts_subst` and `value_within_facts`: a type's facts are its parts'
   once the type arguments and associated types are put in, and a value
   holds no view its type's facts deny, nor one its drop reads.
4. `no_self_view`: no accepted body leaves a value that holds a view of
   itself.

`walk_runs` and `generic_runs` follow: a body accepted with every fact
true, or at an instance's real facts, runs there without a fault.
`loop_unrolls`: a loop whose body the walk accepts from a state it comes
back within has every unrolling accepted, so its runs are covered too.
The examples show each kind of mistake refused, and its run faulting.

## What the compiler must meet

The proofs say nothing of a compiler that breaks one of these:

A. Facts go through a type's parts with its arguments and its associated
   types put in (`sema.zig`: `holdsIn`, `reachOf`, `ownedParts`,
   `runsDropBody`). `facts_subst`.
B. A walk asks an instance only through its facts, and a remembered walk
   is used again only where every fact it asked is the same (`again.zig`:
   `yes`, `factAt`, `failureAt`). `Φ` in `walk`.
C. Every body an instance compiles is walked at that instance: an
   object's and an enum's methods, functions, an API's defaults, and an
   `add`'s methods (`again.zig`: `record`, `checkInstance`,
   `checkReaches`). The walk takes every kind of declaration from one full
   list (`rig.zig`: `declClass`), and emit writes no body that was not
   walked against its own signature (`sema.zig`: `walked_bodies`). `σ`.
D. A yes takes away no loan, no read, and no code, except where the walk
   with every fact false has already judged what a no keeps
   (`origins.zig`: `carryAsked`, `viewsOnlyRead`). `walk_mono`.
E. Each instance walks the side of `$plain` it compiles, and at least one
   (`again.zig`: `compiled`, `elseCompiled`). `sided`.
F. What is taken out of a value, or a call gives, carries every loan the
   value carries that its type can hold. Loans are kept for a variable,
   not for each field (`transfer.zig`: `moveField`, `bindLoopElems`,
   `walkCallBody`; `origins.zig`: `carry`). `next`.
G. A loan on a variable that cannot own what a value views stands for the
   loans that variable holds (`origins.zig`: `mayOwnAs`; `sema.zig`:
   `viewReach`). The model keeps every loan, so this must be exact.
H. A store reaches the variable written, whatever name or captured view
   it goes through, and is refused where what is stored views that
   variable (`origins.zig`: `absorbLoans`, `selfViewIn`; `transfer.zig`:
   `storeThroughCapture`). A call whose self is the variable
   written is let keep a view that only self gives (`generic.zig`:
   `notItself`), since C and `no_self_view` refuse the body that would
   store one. `store`.
I. A drop is let past a view it could read only where no `drop` body of
   the type's reaches that view (`generic.zig`: `dropReads`;
   `exits.zig`), and a value whose drop frees nothing (`dropFrees`) leaves
   what views it whole until its scope ends. `dropVar`.
J. A loop is walked from a state that holds everything its body comes
   back with (`transfer.zig`: `walkLoop`). `loop_unrolls`.
K. What a function value's call stores or gives is judged where the
   instance is known (`generic.zig`: `checkCallables`). Not modelled.

Not modelled either: write views held in values, tasks, early exits, and
what a signature's `from` and `keeps` promise (Calls.lean).

The first of those is an assumption, not only a gap: **no value holds a
write view** (CORE §5; a field of type `!T` is refused, and so is a type
argument that holds one). Two things the compiler does rest on it alone:
a call whose result only reads ends the write views its arguments made
(`transfer.zig`: `endWriteViews`), and a type parameter's value that a call
gives keeps a write loan as a read one (`origins.zig`: `carryResult`,
`viewsOnlyRead`). A rule that lets a value hold a write view takes both
away.
-/

namespace LambdaRig.Generics

/-! ## Types and their facts -/

/-- A type parameter `T`, or its associated type `T.Item`. -/
inductive Atom where
  | param (n : Nat)
  | item (n : Nat)
  deriving DecidableEq, Repr

/-- A type, as far as views and drops go. -/
inductive Ty where
  /-- Plain data. -/
  | int
  /-- An owner of memory that holds no view: a `String`. -/
  | text
  /-- A read view. -/
  | view
  | par (a : Atom)
  /-- An object of two parts, more of them by nesting: whether it has a
  `drop` body of its own, and whether it is an iterator whose items view
  the iterator itself. -/
  | obj (body lends : Bool) (l r : Ty)
  deriving DecidableEq, Repr

/-- What the checker asks of a type. -/
structure Facts where
  /-- A value of it can hold a view. -/
  holds : Bool
  /-- Dropping one runs a `drop` body that can read a view it holds. -/
  reads : Bool
  /-- It holds something itself that a view could see. -/
  owns : Bool
  /-- Its `next` gives a view of the iterator itself. -/
  itself : Bool
  /-- It is not plain data: some instance compiles the code after `else`. -/
  other : Bool
  /-- It may be plain data: some instance compiles the code under `if $plain(T)`. -/
  plain : Bool
  deriving DecidableEq, Repr

/-- The facts of a type, given those of its type parameters: an
object's are its parts'. -/
def Ty.facts (Φ : Atom → Facts) : Ty → Facts
  | .int => ⟨false, false, true, false, false, true⟩
  | .text => ⟨false, false, true, false, true, false⟩
  | .view => ⟨true, false, false, false, true, false⟩
  | .par a => Φ a
  | .obj b n l r =>
    let f := l.facts Φ
    let g := r.facts Φ
    ⟨f.holds || g.holds, f.reads || g.reads || (b && (f.holds || g.holds)), f.owns || g.owns, n,
      b || f.other || g.other, !b && f.plain && g.plain⟩

/-- An instance: a type for each parameter and associated type. -/
abbrev Inst := Atom → Ty

def Ty.subst (σ : Inst) : Ty → Ty
  | .par a => σ a
  | .obj b n l r => .obj b n (l.subst σ) (r.subst σ)
  | τ => τ

/-- Every fact true: what the first of the two walks takes, and what a
parameter that an instance leaves open keeps. -/
def allTrue : Atom → Facts := fun _ => ⟨true, true, true, true, true, true⟩

/-- The instance's real facts: those of the types it gives. -/
def Inst.facts (σ : Inst) : Atom → Facts := fun a => (σ a).facts allTrue

/-! ## Bodies -/

abbrev Var := Nat

/-- A part of a variable's value: the owner a view sees. -/
structure Place where
  root : Var
  path : List Bool
  deriving DecidableEq, Repr

/-- Two places share memory: one is a part of the other. -/
def Place.meets (p q : Place) : Bool :=
  p.root == q.root && (p.path.isPrefixOf q.path || q.path.isPrefixOf p.path)

/-- A body. The drops a scope's end makes are statements here, where
the compiler puts them. -/
inductive Stmt where
  /-- `x = T()`: a new value that holds no view. This form, `move`, and
  `next` drop what `x` holds first, so an assignment to an `x` that holds
  a value is `t = e` and then `x = <t`: the old value drops after `e`. -/
  | make (x : Var)
  /-- `x = <y` -/
  | move (x y : Var)
  /-- `!x.keep(?p)`, or a store in a part of `x`: a view of `p`, or views
  that `p` holds, go anywhere in `x`. -/
  | store (x : Var) (p : Place)
  /-- `x = !it.next()`: an item, which views what `it` views, and `it`
  itself where its `next` lends what it holds. Where it does not, this is
  any part taken out of `it`: `!it.pop()`, a field moved out or returned,
  an element of a loop over owned items. The part may hold any view that
  `it` does: loans are kept for the variable, not for each field. -/
  | next (x it : Var)
  /-- `p = v`, or `!p` given to a call that keeps nothing. -/
  | write (p : Place)
  | use (x : Var)
  /-- The end of `x`'s scope. -/
  | drop (x : Var)
  | seq (s t : Stmt)
  /-- A condition the program decides. -/
  | ite (s t : Stmt)
  /-- `if $plain(τ)`, decided when an instance is compiled. -/
  | plain (τ : Ty) (s t : Stmt)
  deriving Repr

def Stmt.subst (σ : Inst) : Stmt → Stmt
  | .seq s t => .seq (s.subst σ) (t.subst σ)
  | .ite s t => .ite (s.subst σ) (t.subst σ)
  | .plain τ s t => .plain (τ.subst σ) (s.subst σ) (t.subst σ)
  | s => s

/-! ## The walk -/

/-- What is known of a variable: the places its value may view, whether
one of them may have changed or ended since, and whether it may have
moved out. -/
structure Entry where
  loans : List Place := []
  dead : Bool := false
  gone : Bool := true
  deriving Repr

abbrev State := Var → Entry

def State.set (st : State) (x : Var) (e : Entry) : State := fun v => if v = x then e else st v

/-- `p` changes or ends: what views it is dead. A dead value is refused
at its next use, which is the compiler's rule read from the other end:
"`p` cannot change while a view of it is still in use". -/
def State.kill (st : State) (p : Place) : State := fun v =>
  { st v with dead := (st v).dead || (st v).loans.any (·.meets p) }

def State.join (a b : State) : State := fun v =>
  ⟨(a v).loans ++ (b v).loans, (a v).dead || (b v).dead, (a v).gone || (b v).gone⟩

def whole (x : Var) : Place := ⟨x, []⟩

/-- Drop `x`'s value: refused where a `drop` body may read a dead view. -/
def dropVar (f : Facts) (st : State) (x : Var) : Option State :=
  if (st x).dead && f.reads then none else some ((st.kill (whole x)).set x {})

/-- The value of `x`, to read or give away. -/
def live (st : State) (x : Var) : Bool := !(st x).dead && !(st x).gone

/-- The ownership walk of a body whose variables have types `Γ`: the
state after it, or `none` where it breaks a rule. Of a type it asks only
its facts, and of a type parameter only `Φ`. -/
def walk (Φ : Atom → Facts) (Γ : Var → Ty) : Stmt → State → Option State
  | .make x, st => do
    let st ← dropVar ((Γ x).facts Φ) st x
    some (st.set x { gone := false })
  | .move x y, st => do
    let st ← dropVar ((Γ x).facts Φ) st x
    guard (x != y && live st y)
    let e := st y
    some (((st.kill (whole y)).set y {}).set x { e with loans := if ((Γ x).facts Φ).holds then e.loans else [] })
  | .store x p, st => do
    guard (live st x && live st p.root)
    let new := if ((Γ x).facts Φ).holds then p :: (st p.root).loans else []
    -- A value never holds a view of itself.
    guard (new.all (·.root != x))
    some ((st.kill (whole x)).set x { st x with loans := (st x).loans ++ new })
  | .next x it, st => do
    let st ← dropVar ((Γ x).facts Φ) st x
    guard (x != it && live st it)
    let st := st.kill (whole it)
    let own := if ((Γ it).facts Φ).owns && ((Γ it).facts Φ).itself then [whole it] else []
    some (st.set x { loans := if ((Γ x).facts Φ).holds then own ++ (st it).loans else [], gone := false })
  | .write p, st => do
    guard (live st p.root)
    some (st.kill p)
  | .use x, st => do
    guard (live st x)
    some st
  | .drop x, st => dropVar ((Γ x).facts Φ) st x
  | .seq s t, st => do walk Φ Γ t (← walk Φ Γ s st)
  | .ite s t, st => do some ((← walk Φ Γ s st).join (← walk Φ Γ t st))
  | .plain τ s t, st =>
    match (τ.facts Φ).plain, (τ.facts Φ).other with
    | true, true => do some ((← walk Φ Γ s st).join (← walk Φ Γ t st))
    | true, false => walk Φ Γ s st
    | false, _ => walk Φ Γ t st

/-! ## Values, and what a run does -/

/-- A value. A view knows the place it sees and whether that has changed
or ended since the view was made. -/
inductive Val where
  | int
  | text
  /-- A view of what no body ends: a literal, or what the caller owns. -/
  | static
  | view (p : Place) (dead : Bool)
  | obj (body : Bool) (l r : Val)
  deriving Repr

inductive Val.HasTy : Val → Ty → Prop where
  | int : HasTy .int .int
  | text : HasTy .text .text
  | static : HasTy .static .view
  | view {p d} : HasTy (.view p d) .view
  | obj {b n l r τ υ} : HasTy l τ → HasTy r υ → HasTy (.obj b l r) (.obj b n τ υ)

/-- The views a value holds, at any depth. -/
def Val.views : Val → List (Place × Bool)
  | .view p d => [(p, d)]
  | .obj _ l r => l.views ++ r.views
  | _ => []

/-- The views its drop may read: those a `drop` body's object holds. -/
def Val.dropReads : Val → List (Place × Bool)
  | .obj b l r => if b then l.views ++ r.views else l.dropReads ++ r.dropReads
  | _ => []

/-- `p` changes or ends. -/
def Val.kill (p : Place) : Val → Val
  | .view q d => .view q (d || q.meets p)
  | .obj b l r => .obj b (l.kill p) (r.kill p)
  | v => v

/-- What each variable holds; `none` where it has moved out or not begun. -/
abbrev Mem := Var → Option Val

def Mem.set (μ : Mem) (x : Var) (v : Option Val) : Mem := fun y => if y = x then v else μ y
def Mem.kill (μ : Mem) (p : Place) : Mem := fun y => (μ y).map (·.kill p)

/-- What a store or an item may leave in a value: views it was given. -/
def Within (v : Val) (as : List (Place × Bool)) : Prop := ∀ a ∈ v.views, a ∈ as

/-- The ends of dropping `x`: a fault, where a `drop` body reads a dead
view, or the memory after it. -/
inductive Drops (μ : Mem) (x : Var) : Option Mem → Prop where
  | none : μ x = none → Drops μ x (some ((μ.kill (whole x)).set x none))
  | fault {v a} : μ x = some v → a ∈ v.dropReads → a.2 = true → Drops μ x none
  | done {v} : μ x = some v → (∀ a ∈ v.dropReads, a.2 = false) →
      Drops μ x (some ((μ.kill (whole x)).set x none))

/-- The ends a body of closed types `Γ` may have, over every choice its
conditions and calls make: `none` is a fault, a dead view read or a
value used that is not there. Values keep to their types: that is the
type checker's work, not this walk's. -/
inductive Runs (Γ : Var → Ty) : Stmt → Mem → Option Mem → Prop where
  | makeF {x μ} : Drops μ x none → Runs Γ (.make x) μ none
  | make {x μ μ' v} : Drops μ x (some μ') → v.HasTy (Γ x) → Within v [] →
      Runs Γ (.make x) μ (some (μ'.set x (some v)))
  | moveF {x y μ} : Drops μ x none → Runs Γ (.move x y) μ none
  | moveGone {x y μ μ'} : Drops μ x (some μ') → μ' y = none → Runs Γ (.move x y) μ none
  | moveDead {x y μ μ' v a} : Drops μ x (some μ') → μ' y = some v → a ∈ v.views → a.2 = true →
      Runs Γ (.move x y) μ none
  | move {x y μ μ' v} : Drops μ x (some μ') → μ' y = some v → v.HasTy (Γ x) →
      Runs Γ (.move x y) μ (some (((μ'.kill (whole y)).set y none).set x (some v)))
  | storeF {x p μ} : (μ x = none ∨ μ p.root = none) → Runs Γ (.store x p) μ none
  | store {x p μ v w v'} : μ x = some v → μ p.root = some w → v'.HasTy (Γ x) →
      Within v' (v.views ++ (p, false) :: w.views) → Runs Γ (.store x p) μ (some ((μ.kill (whole x)).set x (some v')))
  | nextF {x it μ} : Drops μ x none → Runs Γ (.next x it) μ none
  | nextGone {x it μ μ'} : Drops μ x (some μ') → μ' it = none → Runs Γ (.next x it) μ none
  | next {x it μ μ' w v} : Drops μ x (some μ') → μ' it = some w → v.HasTy (Γ x) →
      -- An item views the iterator itself only where its `next` says so.
      Within v ((if ((Γ it).facts allTrue).owns && ((Γ it).facts allTrue).itself then [(whole it, false)] else []) ++ w.views) →
      Runs Γ (.next x it) μ (some ((μ'.kill (whole it)).set x (some v)))
  | writeF {p μ} : μ p.root = none → Runs Γ (.write p) μ none
  | write {p μ v} : μ p.root = some v → Runs Γ (.write p) μ (some (μ.kill p))
  | useGone {x μ} : μ x = none → Runs Γ (.use x) μ none
  | useDead {x μ v a} : μ x = some v → a ∈ v.views → a.2 = true → Runs Γ (.use x) μ none
  | use {x μ v} : μ x = some v → Runs Γ (.use x) μ (some μ)
  | drop {x μ r} : Drops μ x r → Runs Γ (.drop x) μ r
  | seqF {s t μ} : Runs Γ s μ none → Runs Γ (.seq s t) μ none
  | seq {s t μ μ' r} : Runs Γ s μ (some μ') → Runs Γ t μ' r → Runs Γ (.seq s t) μ r
  | iteL {s t μ r} : Runs Γ s μ r → Runs Γ (.ite s t) μ r
  | iteR {s t μ r} : Runs Γ t μ r → Runs Γ (.ite s t) μ r
  | plainL {τ s t μ r} : (τ.facts allTrue).plain = true → Runs Γ s μ r → Runs Γ (.plain τ s t) μ r
  | plainR {τ s t μ r} : (τ.facts allTrue).plain = false → Runs Γ t μ r → Runs Γ (.plain τ s t) μ r

/-! ## Facts -/

/-- **3a. A type's facts are those of its parts after the instance's
types are put in.** -/
theorem facts_subst (σ : Inst) (τ : Ty) : (τ.subst σ).facts allTrue = τ.facts σ.facts := by
  induction τ with
  | obj b n l r hl hr => simp only [Ty.subst, Ty.facts, hl, hr]
  | _ => rfl

theorem dropReads_views (v : Val) : ∀ a ∈ v.dropReads, a ∈ v.views := by
  induction v with
  | obj b l r hl hr =>
    intro a ha
    cases b <;> simp only [Val.dropReads, Val.views, List.mem_append, ite_true, ite_false,
      Bool.false_eq_true] at ha ⊢
    · exact ha.imp (hl a) (hr a)
    · exact ha
  | _ => intro a ha; simp [Val.dropReads] at ha

/-- **3b. A value holds no more than its type's facts say**: no view
where `holds` is false, and none a drop reads where `reads` is false. -/
theorem value_within_facts {v : Val} {τ : Ty} (h : v.HasTy τ) :
    ((τ.facts allTrue).holds = false → v.views = []) ∧
    ((τ.facts allTrue).reads = false → v.dropReads = []) := by
  induction h with
  | obj _ _ hl hr =>
    rename_i b n l r τ υ _ _
    constructor
    · intro h
      simp only [Ty.facts, Bool.or_eq_false_iff] at h
      simp [Val.views, hl.1 h.1, hr.1 h.2]
    · intro h
      cases b <;> simp only [Ty.facts, Bool.or_eq_false_iff, Bool.true_and, Bool.false_and] at h
      · simp [Val.dropReads, hl.2 h.1.1, hr.2 h.1.2]
      · simp [Val.dropReads, hl.1 h.2.1, hr.1 h.2.2]
  | _ => simp [Ty.facts, Val.views, Val.dropReads]

/-! ## Instances -/

/-- **1. An instance's verdict is that of the body written out.** The
walk with the instance's real facts gives what the walk of the body with
the types put in gives. -/
theorem instance_verdict (σ : Inst) (Γ : Var → Ty) (s : Stmt) : ∀ st : State,
    walk σ.facts Γ s st = walk allTrue (fun x => (Γ x).subst σ) (s.subst σ) st := by
  induction s with
  | seq s t hs ht => intro st; simp only [walk, Stmt.subst, hs, ht]
  | ite s t hs ht => intro st; simp only [walk, Stmt.subst, hs, ht]
  | plain τ s t hs ht => intro st; simp only [walk, Stmt.subst, hs, ht, facts_subst]
  | _ => intro st; simp only [walk, Stmt.subst, facts_subst]

/-! ## The fast path -/

/-- `f` says yes wherever `g` does. -/
def Facts.le (g f : Facts) : Prop :=
  (g.holds → f.holds) ∧ (g.reads → f.reads) ∧ (g.owns → f.owns) ∧ (g.itself → f.itself) ∧
    (g.other → f.other) ∧ (g.plain → f.plain)

/-- More yeses about the type parameters, no fewer about any type. -/
theorem facts_mono {Φ Ψ : Atom → Facts} (h : ∀ a, (Φ a).le (Ψ a)) (τ : Ty) :
    (τ.facts Φ).le (τ.facts Ψ) := by
  induction τ with
  | par a => exact h a
  | obj b n l r hl hr =>
    obtain ⟨a1, a2, a3, a4, a5, a6⟩ := hl
    obtain ⟨b1, b2, b3, b4, b5, b6⟩ := hr
    simp only [Facts.le, Ty.facts, Bool.or_eq_true, Bool.and_eq_true]
    refine ⟨Or.imp a1 b1, Or.imp (Or.imp a2 b2) (And.imp id (Or.imp a1 b1)), Or.imp a3 b3, id,
      Or.imp (Or.imp id a5) b5, And.imp (And.imp id a6) b6⟩
  | _ => simp [Facts.le, Ty.facts]

/-- Every type is plain data or is not: no `if $plain(T)` has both its
sides left out. -/
def Facts.sided (f : Facts) : Prop := f.plain = true ∨ f.other = true

theorem facts_sided {Φ : Atom → Facts} (h : ∀ a, (Φ a).sided) (τ : Ty) : (τ.facts Φ).sided := by
  induction τ with
  | par a => exact h a
  | obj b n l r hl hr =>
    revert hl hr
    simp only [Facts.sided, Ty.facts]
    cases b <;> cases (l.facts Φ).plain <;> cases (l.facts Φ).other <;>
      cases (r.facts Φ).plain <;> cases (r.facts Φ).other <;> simp
  | _ => simp [Facts.sided, Ty.facts]

/-- `b` knows of every loan, death, and move that `a` does. -/
def Entry.le (a b : Entry) : Prop :=
  (∀ p ∈ a.loans, p ∈ b.loans) ∧ (a.dead → b.dead) ∧ (a.gone → b.gone)

def State.le (a b : State) : Prop := ∀ v, (a v).le (b v)

theorem Entry.le_refl (a : Entry) : a.le a := ⟨fun _ h => h, id, id⟩

theorem State.le_set {a b : State} (h : a.le b) (x : Var) {e f : Entry} (he : e.le f) :
    (a.set x e).le (b.set x f) := by
  intro v; unfold State.set; split
  · exact he
  · exact h v

theorem State.le_kill {a b : State} (h : a.le b) (p : Place) : (a.kill p).le (b.kill p) := by
  intro v
  obtain ⟨h1, h2, h3⟩ := h v
  refine ⟨h1, ?_, h3⟩
  simp only [State.kill, Bool.or_eq_true, List.any_eq_true]
  exact Or.imp h2 fun ⟨q, hq, hm⟩ => ⟨q, h1 q hq, hm⟩

theorem State.le_join {a b c d : State} (h : a.le c) (k : b.le d) : (a.join b).le (c.join d) := by
  intro v
  obtain ⟨h1, h2, h3⟩ := h v
  obtain ⟨k1, k2, k3⟩ := k v
  simp only [Entry.le, State.join, List.mem_append, Bool.or_eq_true]
  exact ⟨fun p => Or.imp (h1 p) (k1 p), Or.imp h2 k2, Or.imp h3 k3⟩

theorem State.le_joinL {a c : State} (d : State) (h : a.le c) : a.le (c.join d) := by
  intro v
  obtain ⟨h1, h2, h3⟩ := h v
  simp only [Entry.le, State.join, List.mem_append, Bool.or_eq_true]
  exact ⟨fun p hp => .inl (h1 p hp), .inl ∘ h2, .inl ∘ h3⟩

theorem State.le_joinR {a d : State} (c : State) (h : a.le d) : a.le (c.join d) := by
  intro v
  obtain ⟨h1, h2, h3⟩ := h v
  simp only [Entry.le, State.join, List.mem_append, Bool.or_eq_true]
  exact ⟨fun p hp => .inr (h1 p hp), .inr ∘ h2, .inr ∘ h3⟩

theorem live_le {a b : State} (h : a.le b) {x : Var} (hl : live b x = true) : live a x = true := by
  obtain ⟨_, h2, h3⟩ := h x
  simp only [live, Bool.and_eq_true, Bool.not_eq_true'] at hl ⊢
  exact ⟨Bool.eq_false_iff.2 fun k => by simp [h2 k] at hl,
    Bool.eq_false_iff.2 fun k => by simp [h3 k] at hl⟩

theorem dropVar_le {f g : Facts} (hf : f.le g) {a b b' : State} (h : a.le b) {x : Var}
    (hd : dropVar g b x = some b') : ∃ a', dropVar f a x = some a' ∧ a'.le b' := by
  unfold dropVar at hd ⊢
  split at hd
  · simp at hd
  · rename_i hn
    rw [ite_eq_right]
    · exact ⟨_, rfl, by cases hd; exact State.le_set (State.le_kill h _) x (Entry.le_refl _)⟩
    · intro hc
      simp only [Bool.and_eq_true] at hc hn
      exact hn ⟨(h x).2.1 hc.1, hf.2.1 hc.2⟩

theorem loans_if {f g : Bool} (h : f = true → g = true) {l m : List Place} (hs : ∀ p ∈ l, p ∈ m) :
    ∀ p ∈ (if f then l else []), p ∈ (if g then m else []) := by
  cases f
  · simp
  · simpa [h rfl] using hs

theorem cons_sub (p : Place) {l m : List Place} (hs : ∀ q ∈ l, q ∈ m) :
    ∀ q ∈ p :: l, q ∈ p :: m := by
  intro q hq
  rw [List.mem_cons] at hq ⊢
  exact hq.imp id (hs q)

theorem guard_some {p : Prop} [Decidable p] {u : Unit} :
    (guard p : Option Unit) = some u ↔ p := by
  by_cases h : p <;> simp [guard, failure, h]

/-- **The walk is monotone.** With fewer yeses, from a state that knows
less against the program, it accepts what it accepted, and knows no more. -/
theorem walk_mono {Φ Ψ : Atom → Facts} (hΦ : ∀ a, (Φ a).le (Ψ a)) (hs : ∀ a, (Φ a).sided) (Γ : Var → Ty) (s : Stmt) :
    ∀ {a b b' : State}, a.le b → walk Ψ Γ s b = some b' → ∃ a', walk Φ Γ s a = some a' ∧ a'.le b' := by
  have hF := fun τ => facts_mono hΦ τ
  have hS := fun τ => facts_sided hs τ
  clear hs
  induction s with
  | make x =>
    intro a b b' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw ⊢
    obtain ⟨b1, h1, h2⟩ := hw
    obtain ⟨a1, k1, k2⟩ := dropVar_le (hF (Γ x)) h h1
    cases h2
    exact ⟨_, ⟨a1, k1, rfl⟩, State.le_set k2 x (Entry.le_refl _)⟩
  | move x y =>
    intro a b b' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some, Bool.and_eq_true] at hw ⊢
    obtain ⟨b1, h1, _, ⟨g1, g2⟩, h2⟩ := hw
    obtain ⟨a1, k1, k2⟩ := dropVar_le (hF (Γ x)) h h1
    cases h2
    refine ⟨_, ⟨a1, k1, (), ⟨g1, live_le k2 g2⟩, rfl⟩, ?_⟩
    refine State.le_set (State.le_set (State.le_kill k2 _) y (Entry.le_refl _)) x ?_
    exact ⟨loans_if (hF (Γ x)).1 (k2 y).1, (k2 y).2.1, (k2 y).2.2⟩
  | store x p =>
    intro a b b' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some, Bool.and_eq_true] at hw ⊢
    obtain ⟨_, ⟨g1, g2⟩, _, g3, h2⟩ := hw
    have hs := loans_if (hF (Γ x)).1 (cons_sub p (h p.root).1)
    cases h2
    refine ⟨_, ⟨(), ⟨live_le h g1, live_le h g2⟩, (), ?_, rfl⟩, ?_⟩
    · rw [List.all_eq_true] at g3 ⊢
      exact fun q hq => g3 q (hs q hq)
    · refine State.le_set (State.le_kill h _) x ⟨?_, (h x).2.1, (h x).2.2⟩
      intro q hq
      rw [List.mem_append] at hq ⊢
      exact hq.imp ((h x).1 q) (hs q)
  | next x it =>
    intro a b b' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some, Bool.and_eq_true] at hw ⊢
    obtain ⟨b1, h1, _, ⟨g1, g2⟩, h2⟩ := hw
    obtain ⟨a1, k1, k2⟩ := dropVar_le (hF (Γ x)) h h1
    cases h2
    refine ⟨_, ⟨a1, k1, (), ⟨g1, live_le k2 g2⟩, rfl⟩, ?_⟩
    refine State.le_set (State.le_kill k2 _) x ⟨?_, id, id⟩
    refine loans_if (hF (Γ x)).1 fun q hq => ?_
    rw [List.mem_append] at hq ⊢
    refine hq.imp ?_ ((k2 it).1 q)
    intro hq
    split at hq
    · rename_i hc
      rw [ite_eq_left ⟨(hF (Γ it)).2.2.1 hc.1, (hF (Γ it)).2.2.2.1 hc.2⟩]
      exact hq
    · cases hq
  | write p =>
    intro a b b' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some] at hw ⊢
    obtain ⟨_, g, h2⟩ := hw
    cases h2
    exact ⟨_, ⟨(), live_le h g, rfl⟩, State.le_kill h _⟩
  | use x =>
    intro a b b' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some] at hw ⊢
    obtain ⟨_, g, h2⟩ := hw
    cases h2
    exact ⟨_, ⟨(), live_le h g, rfl⟩, h⟩
  | drop x => intro a b b' h hw; exact dropVar_le (hF (Γ x)) h hw
  | seq s t hs ht =>
    intro a b b' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw ⊢
    obtain ⟨b1, h1, h2⟩ := hw
    obtain ⟨a1, k1, k2⟩ := hs h h1
    obtain ⟨a2, k3, k4⟩ := ht k2 h2
    exact ⟨a2, ⟨a1, k1, k3⟩, k4⟩
  | ite s t hs ht =>
    intro a b b' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw ⊢
    obtain ⟨b1, h1, b2, h2, h3⟩ := hw
    obtain ⟨a1, k1, k2⟩ := hs h h1
    obtain ⟨a2, k3, k4⟩ := ht h h2
    cases h3
    exact ⟨_, ⟨a1, k1, a2, k3, rfl⟩, State.le_join k2 k4⟩
  | plain τ s t hs ht =>
    intro a b b' h hw
    have o := (hF τ).2.2.2.2.1
    have p := (hF τ).2.2.2.2.2
    have sd : (τ.facts Φ).sided := hS τ
    unfold Facts.sided at sd
    simp only [walk] at hw ⊢
    cases p1 : (τ.facts Ψ).plain <;> cases o1 : (τ.facts Ψ).other <;>
      cases p2 : (τ.facts Φ).plain <;> cases o2 : (τ.facts Φ).other <;>
      simp only [p1, o1, p2, o2, Option.bind_eq_bind, Option.bind_eq_some_iff, imp_false,
        not_true_eq_false, Bool.false_eq_true, true_implies, or_self, or_true, true_or] at hw p o sd ⊢
    all_goals first
      | exact ht h hw
      | exact hs h hw
      | (obtain ⟨b1, h1, b2, h2, h3⟩ := hw
         obtain ⟨a1, k1, k2⟩ := hs h h1
         obtain ⟨a2, k3, k4⟩ := ht h h2
         cases h3
         first
         | exact ⟨_, ⟨a1, k1, a2, k3, rfl⟩, State.le_join k2 k4⟩
         | exact ⟨a1, k1, State.le_joinL _ k2⟩
         | exact ⟨a2, k3, State.le_joinR _ k4⟩)

/-- A body run `n + 1` times over. -/
def rounds (s : Stmt) : Nat → Stmt
  | 0 => s
  | n + 1 => .seq s (rounds s n)

/-- **Loops.** The compiler joins the state before a loop with those that
come back to its head until nothing changes, and walks the body from
there. If that walk accepts and comes back to no more than the head has,
every unrolling of the loop is accepted, and ends within the head too. -/
theorem loop_unrolls {Φ : Atom → Facts} (hs : ∀ a, (Φ a).sided) {Γ : Var → Ty} {s : Stmt}
    {head back : State} (hw : walk Φ Γ s head = some back) (hb : back.le head) (n : Nat) :
    ∀ {st : State}, st.le head → ∃ st', walk Φ Γ (rounds s n) st = some st' ∧ st'.le head := by
  have trans : ∀ {a b c : State}, a.le b → b.le c → a.le c := fun h k v =>
    ⟨fun p hp => (k v).1 p ((h v).1 p hp), (k v).2.1 ∘ (h v).2.1, (k v).2.2 ∘ (h v).2.2⟩
  have refl : ∀ a, (Φ a).le (Φ a) := fun _ => ⟨id, id, id, id, id, id⟩
  induction n with
  | zero =>
    intro st h
    obtain ⟨a, h1, h2⟩ := walk_mono refl hs Γ s h hw
    exact ⟨a, h1, trans h2 hb⟩
  | succ n ih =>
    intro st h
    obtain ⟨a, h1, h2⟩ := walk_mono refl hs Γ s h hw
    obtain ⟨b, h3, h4⟩ := ih (trans h2 hb)
    exact ⟨b, by simp [rounds, walk, h1, h3], h4⟩

theorem allTrue_top (σ : Inst) (a : Atom) : (σ.facts a).le (allTrue a) := by simp [Facts.le, allTrue]

/-- A body begins with nothing in its variables; `make` gives it its
parameters, which hold views of nothing the body ends. -/
def start : State := fun _ => {}
def empty : Mem := fun _ => none

/-- **2. The fast path.** A body the walk accepts with every fact true,
it accepts at every instance's real facts. -/
theorem all_true_accepts (σ : Inst) (Γ : Var → Ty) (s : Stmt)
    (h : (walk allTrue Γ s start).isSome) : (walk σ.facts Γ s start).isSome := by
  obtain ⟨b, hb⟩ := Option.isSome_iff_exists.1 h
  obtain ⟨a, ha, _⟩ := walk_mono (allTrue_top σ)
    (fun a => facts_sided (fun _ => .inl rfl) (σ a)) Γ s (fun v => Entry.le_refl _) hb
  simp [ha]

/-! ## A walked body runs -/

/-- What the walk knows of a running body: a variable it calls whole is
there; a value has its type, and views only what the walk says it may,
never itself; and a dead view in it is known. -/
structure Rel (Γ : Var → Ty) (st : State) (μ : Mem) : Prop where
  there : ∀ x, μ x = none → (st x).gone = true
  typed : ∀ x v, μ x = some v → v.HasTy (Γ x)
  loan : ∀ x v, μ x = some v → ∀ a ∈ v.views, a.1 ∈ (st x).loans ∧ a.1.root ≠ x
  dead : ∀ x v, μ x = some v → ∀ a ∈ v.views, a.2 = true → (st x).dead = true

theorem mem_kill {p : Place} {v : Val} : ∀ {a}, a ∈ (v.kill p).views →
    ∃ b ∈ v.views, a = (b.1, b.2 || b.1.meets p) := by
  induction v with
  | view q d => intro a ha; exact ⟨(q, d), by simp [Val.views], by simpa [Val.kill, Val.views] using ha⟩
  | obj b l r hl hr =>
    intro a ha
    simp only [Val.kill, Val.views, List.mem_append] at ha ⊢
    rcases ha with h | h
    · obtain ⟨b, hb, e⟩ := hl h; exact ⟨b, .inl hb, e⟩
    · obtain ⟨b, hb, e⟩ := hr h; exact ⟨b, .inr hb, e⟩
  | _ => intro a ha; simp [Val.kill, Val.views] at ha

theorem hasTy_kill {p : Place} {v : Val} {τ : Ty} (h : v.HasTy τ) : (v.kill p).HasTy τ := by
  induction h with
  | obj _ _ hl hr => exact .obj hl hr
  | int => exact .int
  | text => exact .text
  | static => exact .static
  | view => exact .view

/-- A place changes, in the walk and in the run. -/
theorem Rel.kill {Γ : Var → Ty} {st : State} {μ : Mem} (h : Rel Γ st μ) (p : Place) :
    Rel Γ (st.kill p) (μ.kill p) := by
  have back : ∀ {x v}, μ.kill p x = some v → ∃ w, μ x = some w ∧ v = w.kill p := by
    intro x v hv
    simp only [Mem.kill, Option.map_eq_some_iff] at hv
    obtain ⟨w, h1, h2⟩ := hv
    exact ⟨w, h1, h2.symm⟩
  constructor
  · intro x hx
    simp only [Mem.kill, Option.map_eq_none_iff] at hx
    exact h.there x hx
  · intro x v hv
    obtain ⟨w, hw, rfl⟩ := back hv
    exact hasTy_kill (h.typed x w hw)
  · intro x v hv a ha
    obtain ⟨w, hw, rfl⟩ := back hv
    obtain ⟨b, hb, rfl⟩ := mem_kill ha
    exact h.loan x w hw b hb
  · intro x v hv a ha hd
    obtain ⟨w, hw, rfl⟩ := back hv
    obtain ⟨b, hb, rfl⟩ := mem_kill ha
    simp only [State.kill, Bool.or_eq_true, List.any_eq_true] at hd ⊢
    exact hd.imp (h.dead x w hw b hb) fun hm => ⟨b.1, (h.loan x w hw b hb).1, hm⟩

/-- `x` is given a value the walk knows. -/
theorem Rel.put {Γ : Var → Ty} {st : State} {μ : Mem} (h : Rel Γ st μ) {x : Var} {v : Val} {e : Entry}
    (ht : v.HasTy (Γ x)) (hl : ∀ a ∈ v.views, a.1 ∈ e.loans ∧ a.1.root ≠ x)
    (hd : ∀ a ∈ v.views, a.2 = true → e.dead = true) : Rel Γ (st.set x e) (μ.set x (some v)) := by
  constructor <;> intro y <;> by_cases hy : y = x
  all_goals simp only [Mem.set, State.set, hy, ite_true, ite_false, Option.some.injEq]
  · intro k; cases k
  · exact h.there y
  · rintro _ rfl; exact ht
  · exact h.typed y
  · rintro _ rfl; exact hl
  · exact h.loan y
  · rintro _ rfl; exact hd
  · exact h.dead y

/-- `x` holds nothing now. -/
theorem Rel.end_ {Γ : Var → Ty} {st : State} {μ : Mem} (h : Rel Γ st μ) (x : Var) :
    Rel Γ (st.set x {}) (μ.set x none) := by
  constructor <;> intro y <;> by_cases hy : y = x
  all_goals simp only [Mem.set, State.set, hy, ite_true, ite_false]
  · intro _; trivial
  · exact h.there y
  · intro v k; cases k
  · exact h.typed y
  · intro v k; cases k
  · exact h.loan y
  · intro v k; cases k
  · exact h.dead y

/-- A drop the walk allows reads no dead view. -/
theorem drops_rel {Γ : Var → Ty} {st st' : State} {μ : Mem} {x : Var} {r : Option Mem}
    (hr : Drops μ x r) (h : Rel Γ st μ) (hw : dropVar ((Γ x).facts allTrue) st x = some st') :
    ∃ μ', r = some μ' ∧ Rel Γ st' μ' := by
  unfold dropVar at hw
  split at hw
  · cases hw
  · rename_i hn
    cases hw
    cases hr with
    | none _ => exact ⟨_, rfl, (h.kill _).end_ x⟩
    | done _ _ => exact ⟨_, rfl, (h.kill _).end_ x⟩
    | @fault v a hx ha hd =>
      refine absurd ?_ hn
      rw [Bool.and_eq_true]
      refine ⟨h.dead x v hx a (dropReads_views v a ha) hd, ?_⟩
      cases hf : ((Γ x).facts allTrue).reads
      · rw [(value_within_facts (h.typed x v hx)).2 hf] at ha; cases ha
      · rfl

/-- After `x` is dropped, a value still live views no part of it. -/
theorem drop_root {f : Facts} {st st' : State} {x y : Var} (hw : dropVar f st x = some st')
    (hy : live st' y = true) : ∀ q ∈ (st' y).loans, q.root ≠ x := by
  unfold dropVar at hw
  split at hw
  · cases hw
  · cases hw
    intro q hq hr
    by_cases hxy : y = x
    · simp [State.set, hxy] at hq
    · simp only [live, State.set, hxy, ite_false, State.kill, Bool.and_eq_true, Bool.not_eq_true',
        Bool.or_eq_false_iff, List.any_eq_false] at hy hq
      exact hy.1.2 q hq (by simp [Place.meets, whole, hr])

theorem live_there {Γ : Var → Ty} {st : State} {μ : Mem} (h : Rel Γ st μ) {x : Var}
    (hl : live st x = true) : μ x ≠ none := by
  intro k; simp [live, h.there x k] at hl

theorem live_dead {Γ : Var → Ty} {st : State} {μ : Mem} (h : Rel Γ st μ) {x : Var} {v : Val}
    (hl : live st x = true) (hx : μ x = some v) : ∀ a ∈ v.views, a.2 ≠ true := by
  intro a ha k; simp [live, h.dead x v hx a ha k] at hl

/-- A value holds a view only where its type's facts say it can. -/
theorem holds_of {v : Val} {τ : Ty} (h : v.HasTy τ) {a} (ha : a ∈ v.views) :
    (τ.facts allTrue).holds = true := by
  cases hf : (τ.facts allTrue).holds
  · rw [(value_within_facts h).1 hf] at ha; cases ha
  · rfl

theorem Rel.joinL {Γ : Var → Ty} {st : State} {μ : Mem} (h : Rel Γ st μ) (u : State) :
    Rel Γ (st.join u) μ := by
  constructor
  · intro x hx; simp [State.join, h.there x hx]
  · exact h.typed
  · intro x v hx a ha
    exact ⟨List.mem_append_left _ (h.loan x v hx a ha).1, (h.loan x v hx a ha).2⟩
  · intro x v hx a ha hd; simp [State.join, h.dead x v hx a ha hd]

theorem Rel.joinR {Γ : Var → Ty} {st : State} {μ : Mem} (h : Rel Γ st μ) (u : State) :
    Rel Γ (u.join st) μ := by
  constructor
  · intro x hx; simp [State.join, h.there x hx]
  · exact h.typed
  · intro x v hx a ha
    exact ⟨List.mem_append_right _ (h.loan x v hx a ha).1, (h.loan x v hx a ha).2⟩
  · intro x v hx a ha hd; simp [State.join, h.dead x v hx a ha hd]

/-- **Each step the walk accepts runs, and what the walk knows stays
true.** -/
theorem walk_rel {Γ : Var → Ty} {s : Stmt} {μ : Mem} {r : Option Mem} (hr : Runs Γ s μ r) :
    ∀ {st st' : State}, Rel Γ st μ → walk allTrue Γ s st = some st' →
      ∃ μ', r = some μ' ∧ Rel Γ st' μ' := by
  induction hr with
  | makeF hd =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw
    obtain ⟨_, h1, _⟩ := hw
    obtain ⟨_, k, _⟩ := drops_rel hd h h1; cases k
  | make hd ht hv =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw
    obtain ⟨_, h1, h2⟩ := hw
    obtain ⟨_, k, hrel⟩ := drops_rel hd h h1
    cases k; cases h2
    exact ⟨_, rfl, hrel.put ht (fun a ha => absurd (hv a ha) (by simp))
      (fun a ha => absurd (hv a ha) (by simp))⟩
  | moveF hd =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw
    obtain ⟨_, h1, _⟩ := hw
    obtain ⟨_, k, _⟩ := drops_rel hd h h1; cases k
  | moveGone hd hy =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some, Bool.and_eq_true] at hw
    obtain ⟨_, h1, _, ⟨_, g⟩, _⟩ := hw
    obtain ⟨_, k, hrel⟩ := drops_rel hd h h1
    cases k; exact absurd hy (live_there hrel g)
  | moveDead hd hy ha hdead =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some, Bool.and_eq_true] at hw
    obtain ⟨_, h1, _, ⟨_, g⟩, _⟩ := hw
    obtain ⟨_, k, hrel⟩ := drops_rel hd h h1
    cases k; exact absurd hdead (live_dead hrel g hy _ ha)
  | move hd hy ht =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some, Bool.and_eq_true] at hw
    obtain ⟨_, h1, _, ⟨_, g⟩, h2⟩ := hw
    obtain ⟨_, k, hrel⟩ := drops_rel hd h h1
    cases k; cases h2
    refine ⟨_, rfl, ((hrel.kill _).end_ _).put ht (fun a ha => ?_)
      (fun a ha k => absurd k (live_dead hrel g hy a ha))⟩
    have hl := (hrel.loan _ _ hy a ha).1
    exact ⟨by simpa [holds_of ht ha] using hl, drop_root h1 g _ hl⟩
  | storeF hn =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some, Bool.and_eq_true] at hw
    obtain ⟨_, ⟨g1, g2⟩, _⟩ := hw
    exact (hn.elim (live_there h g1) (live_there h g2)).elim
  | @store x p _ _ _ _ hx hp ht hv =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some, Bool.and_eq_true] at hw
    obtain ⟨_, ⟨g1, g2⟩, _, g3, h2⟩ := hw
    cases h2
    rw [List.all_eq_true] at g3
    refine ⟨_, rfl, (h.kill _).put ht (fun a ha => ?_) (fun a ha k => ?_)⟩
    · have hh := holds_of ht ha
      have := hv a ha
      simp only [List.mem_append, List.mem_cons] at this
      simp only [hh, ite_true, List.mem_append] at g3 ⊢
      rcases this with k | k | k
      · exact ⟨.inl (h.loan _ _ hx a k).1, (h.loan _ _ hx a k).2⟩
      · subst k; exact ⟨.inr (by simp), by simpa using g3 _ (List.mem_cons_self ..)⟩
      · have hl := List.mem_cons_of_mem p (h.loan _ _ hp a k).1
        exact ⟨.inr hl, by simpa using g3 _ hl⟩
    · have := hv a ha
      simp only [List.mem_append, List.mem_cons] at this
      rcases this with q | q | q
      · exact absurd k (live_dead h g1 hx a q)
      · subst q; cases k
      · exact absurd k (live_dead h g2 hp a q)
  | nextF hd =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw
    obtain ⟨_, h1, _⟩ := hw
    obtain ⟨_, k, _⟩ := drops_rel hd h h1; cases k
  | nextGone hd hy =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some, Bool.and_eq_true] at hw
    obtain ⟨_, h1, _, ⟨_, g⟩, _⟩ := hw
    obtain ⟨_, k, hrel⟩ := drops_rel hd h h1
    cases k; exact absurd hy (live_there hrel g)
  | next hd hy ht hv =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some, Bool.and_eq_true] at hw
    obtain ⟨_, h1, _, ⟨hne, g⟩, h2⟩ := hw
    obtain ⟨_, k, hrel⟩ := drops_rel hd h h1
    cases k; cases h2
    refine ⟨_, rfl, (hrel.kill _).put ht (fun a ha => ?_) (fun a ha k => ?_)⟩
    · simp only [holds_of ht ha, ite_true, List.mem_append]
      rcases List.mem_append.1 (hv a ha) with k | k
      · split at k
        · rename_i hc
          simp only [List.mem_singleton] at k
          subst k
          rw [Bool.and_eq_true] at hc
          refine ⟨.inl (by simp [hc.1, hc.2]), ?_⟩
          simpa [whole] using fun e => (by simpa using hne : ¬ _ = _) (Eq.symm e)
        · cases k
      · have hl := (hrel.loan _ _ hy a k).1
        exact ⟨.inr hl, drop_root h1 g _ hl⟩
    · rcases List.mem_append.1 (hv a ha) with q | q
      · split at q
        · simp only [List.mem_singleton] at q; subst q; cases k
        · cases q
      · exact absurd k (live_dead hrel g hy a q)
  | writeF hn =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some] at hw
    obtain ⟨_, g, _⟩ := hw
    exact absurd hn (live_there h g)
  | write _ =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some] at hw
    obtain ⟨_, g, h2⟩ := hw
    cases h2; exact ⟨_, rfl, h.kill _⟩
  | useGone hn =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some] at hw
    obtain ⟨_, g, _⟩ := hw
    exact absurd hn (live_there h g)
  | useDead hx ha hd =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some] at hw
    obtain ⟨_, g, _⟩ := hw
    exact absurd hd (live_dead h g hx _ ha)
  | use _ =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff, guard_some] at hw
    obtain ⟨_, _, h2⟩ := hw
    cases h2; exact ⟨_, rfl, h⟩
  | drop hd => intro st st' h hw; exact drops_rel hd h hw
  | seqF _ ih =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw
    obtain ⟨_, h1, _⟩ := hw
    obtain ⟨_, k, _⟩ := ih h h1; cases k
  | seq _ _ ih1 ih2 =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw
    obtain ⟨_, h1, h2⟩ := hw
    obtain ⟨_, k, hrel⟩ := ih1 h h1
    cases k; exact ih2 hrel h2
  | iteL _ ih =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw
    obtain ⟨_, h1, _, h2, h3⟩ := hw
    cases h3
    obtain ⟨m, k, hrel⟩ := ih h h1
    exact ⟨m, k, hrel.joinL _⟩
  | iteR _ ih =>
    intro st st' h hw
    simp only [walk, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw
    obtain ⟨_, h1, _, h2, h3⟩ := hw
    cases h3
    obtain ⟨m, k, hrel⟩ := ih h h2
    exact ⟨m, k, hrel.joinR _⟩
  | @plainL τ s t μ r hp _ ih =>
    intro st st' h hw
    cases ho : (τ.facts allTrue).other <;>
      simp only [walk, hp, ho, Option.bind_eq_bind, Option.bind_eq_some_iff] at hw
    · exact ih h hw
    · obtain ⟨_, h1, _, h2, h3⟩ := hw
      cases h3
      obtain ⟨m, k, hrel⟩ := ih h h1
      exact ⟨m, k, hrel.joinL _⟩
  | plainR hp _ ih =>
    intro st st' h hw
    simp only [walk, hp] at hw
    exact ih h hw

theorem rel_start (Γ : Var → Ty) : Rel Γ start empty :=
  ⟨fun _ _ => rfl, by simp [empty], by simp [empty], by simp [empty]⟩

/-- **A walked body runs**: `accepts_runs` for this language. -/
theorem walk_runs {Γ : Var → Ty} {s : Stmt}
    (h : (walk allTrue Γ s start).isSome) : ¬ Runs Γ s empty none := by
  intro hr
  obtain ⟨st, hst⟩ := Option.isSome_iff_exists.1 h
  obtain ⟨_, h, _⟩ := walk_rel hr (rel_start Γ) hst
  cases h

/-- **1 and 2 with it: generic code is sound.** A body accepted with
every fact true, or at an instance's real facts, runs at that instance
without a fault. -/
theorem generic_runs (σ : Inst) (Γ : Var → Ty) (s : Stmt)
    (h : (walk allTrue Γ s start).isSome ∨ (walk σ.facts Γ s start).isSome) :
    ¬ Runs (fun x => (Γ x).subst σ) (s.subst σ) empty none := by
  refine walk_runs ?_
  rw [← instance_verdict]
  exact h.elim (all_true_accepts σ Γ s) id

/-- **4. No accepted body leaves a value holding a view of itself.** -/
theorem no_self_view {Γ : Var → Ty} {s : Stmt} {μ : Mem}
    (h : (walk allTrue Γ s start).isSome) (hr : Runs Γ s empty (some μ)) :
    ∀ x v, μ x = some v → ∀ a ∈ v.views, a.1.root ≠ x := by
  obtain ⟨st, hst⟩ := Option.isSome_iff_exists.1 h
  obtain ⟨_, h, hrel⟩ := walk_rel hr (rel_start Γ) hst
  cases h
  exact fun x v hx a ha => (hrel.loan x v hx a ha).2

/-! ## Examples: what is refused, what runs, and what goes wrong

`K` holds a view and reads it in its `drop` body, `Q` holds one with no
`drop` body, and plain data is `int`. `blind` answers no to every
question about a view, as a checker does that asks none of a type
parameter: it accepts each program below that faults. -/

section Examples

def K : Ty := .obj true false .view .text
def Q : Ty := .obj false false .view .text
def T : Ty := .par (.param 0)
def Item : Ty := .par (.item 0)

/-- The instance that gives every parameter and associated type `τ`. -/
def all (τ : Ty) : Inst := fun _ => τ
def blind : Atom → Facts := fun _ => ⟨false, false, true, true, true, true⟩

def accepts (Φ : Atom → Facts) (Γ : List Ty) (s : Stmt) : Bool :=
  (walk Φ (fun x => Γ.getD x .int) s start).isSome

/-- The end of a run at the instance `σ`. -/
def Ends (σ : Inst) (Γ : List Ty) (s : Stmt) (r : Option Mem) : Prop :=
  Runs (fun x => ((fun x => Γ.getD x .int) x).subst σ) (s.subst σ) empty r

infixr:60 " ;; " => Stmt.seq

/-- A `K` or `Q` that views nothing the body ends, and one that views `p`. -/
def fresh (b : Bool) : Val := .obj b .static .text
def seeing (b : Bool) (p : Place) (dead : Bool := false) : Val := .obj b (.view p dead) .text

theorem fresh_K : (fresh true).HasTy K := .obj .static .text
theorem fresh_Q : (fresh false).HasTy Q := .obj .static .text
theorem seeing_K {p d} : (seeing true p d).HasTy K := .obj .view .text
theorem seeing_Q {p d} : (seeing false p d).HasTy Q := .obj .view .text

/-- **Hole 1, a view of itself.** `!o.a.keep(?o.s)`, then `o.s = …`. A
closure that captured `!o` and does the same makes the same store. -/
def own : Stmt := .make 0 ;; .store 0 ⟨0, [true]⟩ ;; .write ⟨0, [true]⟩ ;; .use 0
def ownΓ : List Ty := [.obj false false T .text]

example : accepts blind ownΓ own = true := by decide
example : accepts allTrue ownΓ own = false := by decide
example : accepts (all K).facts ownΓ own = false := by decide
example : accepts (all .int).facts ownΓ own = true := by decide
example : Ends (all K) ownΓ own none := by
  refine .seq (.make (v := .obj false (fresh true) .text) (.none rfl) (.obj fresh_K .text) ?_)
    (.seq (.store (v' := .obj false (seeing true ⟨0, [true]⟩) .text) rfl rfl (.obj seeing_K .text) ?_)
      (.seq (.write rfl) (.useDead (a := (⟨0, [true]⟩, true)) rfl ?_ rfl)))
  all_goals simp [Within, Val.views, fresh, seeing, Val.kill, Place.meets]

/-- **Hole 2, a `T` taken out from beside a view.** `q.v` views `s`; `x`
is taken out of `q` and may view all that `q` does; then `s` changes. -/
def beside : Stmt :=
  .make 0 ;; .make 1 ;; .store 1 (whole 0) ;; .next 2 1 ;; .write (whole 0) ;; .use 2
def besideΓ : List Ty := [.text, .obj false false T .view, T]

example : accepts blind besideΓ beside = true := by decide
example : accepts (all K).facts besideΓ beside = false := by decide
example : accepts (all .int).facts besideΓ beside = true := by decide
example : Ends (all K) besideΓ beside none := by
  refine .seq (.make (v := .text) (.none rfl) .text ?_)
    (.seq (.make (v := .obj false (fresh true) .static) (.none rfl) (.obj fresh_K .static) ?_)
    (.seq (.store (v' := .obj false (seeing true (whole 0)) .static) rfl rfl (.obj seeing_K .static) ?_)
    (.seq (.next (v := seeing true (whole 0)) (.none rfl) rfl seeing_K ?_)
    (.seq (.write rfl) (.useDead (a := (whole 0, true)) rfl ?_ rfl)))))
  all_goals simp [Within, Val.views, fresh, seeing, Val.kill, Place.meets, whole]

/-- **Hole 3, an associated type stored in a field.** `h.got` is a
`J.Item` that views `h.j`: `!h.got.push(?h.j.make())`. A holder said to
hold no view because its field's type is `J.Item` accepts it (`blind`). -/
def assoc : Stmt := .make 0 ;; .store 0 ⟨0, [false]⟩ ;; .write ⟨0, [false]⟩ ;; .drop 0
def assocΓ : List Ty := [.obj false false .text Item]

example : accepts blind assocΓ assoc = true := by decide
example : accepts (all K).facts assocΓ assoc = false := by decide
example : Ends (all K) assocΓ assoc none := by
  refine .seq (.make (v := .obj false .text (fresh true)) (.none rfl) (.obj .text fresh_K) ?_)
    (.seq (.store (v' := .obj false .text (seeing true ⟨0, [false]⟩)) rfl rfl (.obj .text seeing_K) ?_)
    (.seq (.write rfl) (.drop (.fault (a := (⟨0, [false]⟩, true)) rfl ?_ rfl))))
  all_goals simp [Within, Val.views, Val.dropReads, fresh, seeing, Val.kill, Place.meets]

/-- **Hole 4, a `drop` body reads a dead view.** `s` ends before the
older `x`, which views it. With no `drop` body, nothing reads it. -/
def younger : Stmt := .make 0 ;; .make 1 ;; .store 0 (whole 1) ;; .drop 1 ;; .drop 0
def youngerΓ : List Ty := [T, .text]

example : accepts blind youngerΓ younger = true := by decide
example : accepts (all K).facts youngerΓ younger = false := by decide
example : accepts (all Q).facts youngerΓ younger = true := by decide
example : Ends (all K) youngerΓ younger none := by
  refine .seq (.make (v := fresh true) (.none rfl) fresh_K ?_)
    (.seq (.make (v := .text) (.none rfl) .text ?_)
    (.seq (.store (v' := seeing true (whole 1)) rfl rfl seeing_K ?_)
    (.seq (.drop (.done (v := .text) rfl ?_))
      (.drop (.fault (a := (whole 1, true)) rfl ?_ rfl)))))
  all_goals simp [Within, Val.views, Val.dropReads, fresh, seeing, Val.kill, Place.meets, whole]

/-- **Hole 5, `$plain`.** Each instance compiles one side, and is judged by
that side; with every fact true both are walked. -/
def elseBad : Stmt := .plain T (.make 1) own
def thenBad : Stmt := .plain T own (.make 0 ;; .use 0)

example : accepts allTrue (ownΓ ++ [.text]) elseBad = false := by decide
example : accepts (all K).facts (ownΓ ++ [.text]) elseBad = false := by decide
example : accepts (all .int).facts (ownΓ ++ [.text]) elseBad = true := by decide
example : accepts allTrue ownΓ thenBad = false := by decide
example : accepts (all K).facts ownΓ thenBad = true := by decide
example : Ends (all K) (ownΓ ++ [.text]) elseBad none := by
  refine .plainR rfl (.seq (.make (v := .obj false (fresh true) .text) (.none rfl) (.obj fresh_K .text) ?_)
    (.seq (.store (v' := .obj false (seeing true ⟨0, [true]⟩) .text) rfl rfl (.obj seeing_K .text) ?_)
      (.seq (.write rfl) (.useDead (a := (⟨0, [true]⟩, true)) rfl ?_ rfl))))
  all_goals simp [Within, Val.views, fresh, seeing, Val.kill, Place.meets]

/-- **An ordinary program**: `x` keeps a view of an older `s`, is used, and
ends first. Accepted with every fact true, so at every instance. -/
def ordinary : Stmt :=
  .make 0 ;; .make 1 ;; .store 1 (whole 0) ;; .use 1 ;; .drop 1 ;; .write (whole 0) ;; .drop 0
def ordinaryΓ : List Ty := [.text, T]

example : accepts allTrue ordinaryΓ ordinary = true := by decide
example : ∃ μ, Ends (all K) ordinaryΓ ordinary (some μ) := by
  refine ⟨_, .seq (.make (v := .text) (.none rfl) .text ?_)
    (.seq (.make (v := fresh true) (.none rfl) fresh_K ?_)
    (.seq (.store (v' := seeing true (whole 0)) rfl rfl seeing_K ?_)
    (.seq (.use rfl)
    (.seq (.drop (.done (v := seeing true (whole 0)) rfl ?_))
    (.seq (.write rfl) (.drop (.done (v := .text) rfl ?_)))))))⟩
  all_goals simp [Within, Val.views, Val.dropReads, fresh, seeing, whole]

/-- **Another**: two items of an iterator that lends its own, each used and
ended before the next, then a move of what is left. -/
def items : Stmt :=
  .make 0 ;; .next 1 0 ;; .use 1 ;; .next 1 0 ;; .use 1 ;; .drop 1 ;; .move 2 0 ;; .use 2 ;; .drop 2
def itemsΓ : List Ty := [.obj false true T .text, Item, .obj false true T .text]

example : accepts allTrue itemsΓ items = true := by decide
example : ∃ μ, Ends (all Q) itemsΓ items (some μ) := by
  refine ⟨_, .seq (.make (v := .obj false (fresh false) .text) (.none rfl) (.obj fresh_Q .text) ?_)
    (.seq (.next (v := seeing false (whole 0)) (.none rfl) rfl seeing_Q ?_)
    (.seq (.use rfl)
    (.seq (.next (v := seeing false (whole 0)) (.done (v := seeing false (whole 0)) rfl ?_) rfl seeing_Q ?_)
    (.seq (.use rfl)
    (.seq (.drop (.done (v := seeing false (whole 0)) rfl ?_))
    (.seq (.move (v := .obj false (fresh false) .text) (.none rfl) rfl (.obj fresh_Q .text))
    (.seq (.use rfl) (.drop (.done (v := .obj false (fresh false) .text) rfl ?_)))))))))⟩
  all_goals simp [Within, Val.views, Val.dropReads, fresh, seeing, whole, itemsΓ, Ty.subst, Ty.facts, Q]

end Examples

/-! ## The axioms: no more than Lean's standard three -/

/-- info: 'LambdaRig.Generics.instance_verdict' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in #print axioms instance_verdict

/-- info: 'LambdaRig.Generics.all_true_accepts' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in #print axioms all_true_accepts

/-- info: 'LambdaRig.Generics.facts_subst' depends on axioms: [propext] -/
#guard_msgs in #print axioms facts_subst

/-- info: 'LambdaRig.Generics.value_within_facts' depends on axioms: [propext] -/
#guard_msgs in #print axioms value_within_facts

/-- info: 'LambdaRig.Generics.walk_runs' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in #print axioms walk_runs

/-- info: 'LambdaRig.Generics.generic_runs' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in #print axioms generic_runs

/-- info: 'LambdaRig.Generics.no_self_view' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in #print axioms no_self_view

/-- info: 'LambdaRig.Generics.loop_unrolls' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in #print axioms loop_unrolls

end LambdaRig.Generics
