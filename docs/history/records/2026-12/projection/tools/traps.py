#!/usr/bin/env python3
"""traps.py OUT.jsonl: hand-written programs where an implementation of the projection (r073/PROJECTION-spec.md) is most likely to go
wrong, unsoundness first. Rows in proj.py's format. A trap written `Q` is the bare program with each `?` the rule makes redundant
written as `?Q`; its `?` twin is the same text with `?Q` -> `?`, and its bare form with `?Q` -> ``.
`out`: the expected output of an accepted program under the rule (filled by outs.py from the twin's run on v0.7.2 where the twin is
legal today; else written here)."""
import json, sys
PRE = '''obj In
  name: String
  n: Int

  fun nam(?@) -> ?String
    ?@name

obj Pt
  x: Int
  y: Int

obj R
  name: String
  n: Int
  pt: Pt
  inn: In
  xs: List[String]
  ins: List[In]
  hv: ?String
  m: Map[Int, String]
  bx: ^In
  sh: *In
  tk: Tok

enum Tok
  who(p: In)
  num(n: Int)

enum ER
  has(r: R)
  no

obj W
  r: ?R

obj Box[T]
  value: T

fun mk(s: Static) -> String
  String(s, "!")

fun mki(s: Static) -> In
  In(name: mk(s), n: 3)

fun mkr(s: Static, t: ?String) -> R
  xs = List[String]()
  !xs.push(mk("x0"))
  !xs.push(mk("x1"))
  ins = List[In]()
  !ins.push(mki("i0"))
  m = Map[Int, String]()
  !m.put(1, mk("m1"))
  R(name: mk(s), n: 5, pt: Pt(x: 1, y: 2), inn: mki("inn"), xs: <xs, ins: <ins, hv: t, m: <m, bx: ^mki("bx"), sh: *mki("sh"), tk: Tok.who(p: mki("who")))

fun mkrs(t: ?String) -> List[R]
  x = List[R]()
  !x.push(mkr("r0", t))
  !x.push(mkr("r1", t))
  <x

fun first(rs: ?List[R]) -> ?R
  ?rs[0]

fun pass(r: ?R) -> ?R
  r

fun passi(i: ?In) -> ?In
  i

fun idv[T](x: T) -> T
  x

fun yes() -> Bool
  mk("y").len > 1

fun work(v: ?String) -> Int
  v.len

sub clr(t: !String)
  t = String("gone gone gone gone gone gone gone")

'''
T = []
def t(id, now, proj, body, why, q=None, out=None, line=None, nrep=None, fix=None, nofix=None, twin_want=None):
    """body: text after PRE; a top-level body with no `sub main` is put in one. `?Q` marks a `?` the rule makes redundant."""
    if 'sub main()' not in body: body = 'sub main()\n' + ''.join('  ' + l + '\n' if l else '\n' for l in body.strip('\n').split('\n'))
    bare = PRE + body.replace('?Q', ''); twin = PRE + body.replace('?Q', '?') if '?Q' in body else None
    ln = None
    if line:
        ln = next(i for i, l in enumerate(bare.split('\n'), 1) if l.strip() == line)
    fam = 'trap.' + id
    T.append(dict(id=fam + ':-', fam=fam, src=bare, want_now=now, want_proj=proj, twin=fam + ':?' if twin else None, equiv=bool(twin) and twin_want is None, why=why, q=q, out=out, line=ln, nrep=nrep, fix=fix, nofix=nofix))
    if twin: T.append(dict(id=fam + ':?', fam=fam, src=twin, want_now=twin_want or proj, want_proj=twin_want or proj, twin=None, equiv=False, why='every `?` written', q=q, out=out, line=None, nrep=None, fix=None, nofix=None))
OK, MARK, OWN, ANY, REF = 'OK', 'MARK', 'OWN', 'ANY', 'REF'
# --- 1. Today's use-after-free (v0.7.2 accepts these; RIG_SANITIZE=1 aborts): a call or method through a `?T` result of a made value.
# The rule makes `?T` results "existing read views" and paths through them views, so this is the class it widens.
t('uaf_pass_mth', ANY, ANY, 'k = passi(mki("a")).nam()\nprint(k)', 'a method through a view of a made value: the value dies at the statement (v0.7.2 accepts it: a use after free)')
t('uaf_first_mth', ANY, ANY, 't = mk("t")\nk = first(mkrs(?t)).inn.nam()\nprint(k)', 'as above, through a field (v0.7.2 accepts it)')
t('uaf_first_get', ANY, ANY, 't = mk("t")\nk = first(mkrs(?t)).m.get(1) ?? "none"\nprint(k)', 'Map.get through a view of a made List (v0.7.2 accepts it)')
t('uaf_first_getq', ANY, ANY, 't = mk("t")\nk = ?first(mkrs(?t)).m.get(1) ?? "none"\nprint(k)', 'the same with the `?` written (v0.7.2 accepts it)')
t('uaf_push_mth', ANY, ANY, 't = mk("t")\nl = List[?String]()\n!l.push(first(mkrs(?t)).inn.nam())\nfor z in l\n  print(z)', 'kept by a push (v0.7.2 accepts it)')
t('uaf_pass_fld', ANY, ANY, 't = mk("t")\nk = ?Qpass(mkr("a", ?t)).name\nprint(k)', 'spec item 5: `pass(mk()).name` is judged as its `?` form: rejected')
t('uaf_pass_inn_nam', ANY, ANY, 't = mk("t")\nk = ?Qpass(mkr("a", ?t)).inn.nam()\nprint(k)', 'a method through a projected path from a made value')
t('uaf_pass_hdr', ANY, ANY, 't = mk("t")\nk: ?String = "q"\nfor x in ?Qpass(mkr("a", ?t)).xs\n  k = x\nprint(k)', 'a header over a path from a made value: its names die with it')
t('uaf_pass_idx', ANY, ANY, 't = mk("t")\nk = ?Qfirst(mkrs(?t)).ins[0].name\nprint(k)', 'an index then a field, from a view of a made List')
t('ok_pass_temp_use', OK, OK, 't = mk("t")\nprint(pass(mkr("a", ?t)).name, first(mkrs(?t)).inn.nam())', 'used in its statement: fine')
t('ok_pass_temp_copy', OK, OK, 't = mk("t")\nn = pass(mkr("a", ?t)).n + first(mkrs(?t)).inn.n\nprint(n)', 'plain data copied out of a made value: fine')
# --- 2. A projected view must carry the loans of the view it is reached through
t('ret_par_change', MARK, OWN, 'fun f(r: ?R) -> ?String\n  ?Qr.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  k = f(?rr)\n  rr = mkr("b", ?t)\n  print(k)\n', 'the result views rr: reassigning rr while it is used is the loan check\'s error')
t('ret_par_ok', MARK, OK, 'fun f(r: ?R) -> ?String\n  ?Qr.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  k = f(?rr)\n  print(k)\n  rr = mkr("b", ?t)\n  print(rr.n)\n', 'used, then rr changes: fine')
t('loop_clear', MARK, OWN, 't = mk("t")\nrs = mkrs(?t)\nk: ?String = "q"\nfor r in ?rs\n  k = ?Qr.name\n!rs.clear()\nprint(k)', '`for r in ?rs` makes r a view; `k = r.name` views rs, which changes')
t('loop_ok', MARK, OK, 't = mk("t")\nrs = mkrs(?t)\nk: ?String = "q"\nfor r in ?rs\n  k = ?Qr.name\nprint(k)\n!rs.clear()', 'the last pass\'s name: r1!')
t('hdr_ret_change', MARK, OWN, 'fun f(r: ?R) -> ?String\n  for x in ?Qr.xs\n    return x\n  "none"\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  k = f(?rr)\n  !rr.xs.clear()\n  print(k)\n', 'a header over a projected place: its name views rr.xs')
t('hdr_ret_ok', MARK, OK, 'fun f(r: ?R) -> ?String\n  for x in ?Qr.xs\n    return x\n  "none"\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'x0!')
t('repoint_old', MARK, OWN, 't = mk("t")\na = mkr("a", ?t)\nb = mkr("b", ?t)\nr = ?a\nk = ?Qr.name\nr = ?b\na = mkr("c", ?t)\nprint(k, r.n)', 'k carries a\'s loan, not the name r\'s: a changes while k is used')
t('repoint_new', MARK, OK, 't = mk("t")\na = mkr("a", ?t)\nb = mkr("b", ?t)\nr = ?a\nk = ?Qr.name\nr = ?b\nprint(k, r.name)\nb = mkr("c", ?t)\nprint(b.n)', 'k views a, r now views b: a! b!')
t('repoint_new_chg', MARK, OK, 't = mk("t")\na = mkr("a", ?t)\nb = mkr("b", ?t)\nr = ?a\nk = ?Qr.name\nr = ?a\nb = mkr("c", ?t)\nprint(k, r.n)', 'b changes: k views a only (a! 5)')
t('vfld_holder_repoint', MARK, OK, 't = mk("t")\na = mkr("a", ?t)\nb = mkr("b", ?t)\nw = W(r: ?a)\nk = ?Qw.r.name\nw = W(r: ?b)\nprint(k, w.r.name)', 'Q2; a view reached through a view field carries the field\'s loans (clarification 5), not w\'s', q='Q2')
t('vfld_target_change', MARK, OWN, 't = mk("t")\na = mkr("a", ?t)\nw = W(r: ?a)\nk = ?Qw.r.name\na = mkr("c", ?t)\nprint(k)', 'Q2; the target changes while the view is used', q='Q2')
t('velt_list_clear', MARK, OK, 't = mk("t")\na = mkr("a", ?t)\nvs = List[?R]()\n!vs.push(?a)\nk = ?Qvs[0].name\n!vs.clear()\nprint(k)', 'Q2; an element of a List[?R] is an existing view: the List may change', q='Q2')
t('velt_target_change', MARK, OWN, 't = mk("t")\na = mkr("a", ?t)\nvs = List[?R]()\n!vs.push(?a)\nk = ?Qvs[0].name\na = mkr("c", ?t)\nprint(k)', 'Q2; the target changes', q='Q2')
t('local_view_scope', MARK, OWN, 'k: ?String = "q"\nif yes()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  r = ?rr\n  k = ?Qr.name\nprint(k)', 'the owner dies with its block')
t('ret_local_view', MARK, OWN, 'fun f() -> ?String\n  t = mk("t")\n  rr = mkr("a", ?t)\n  r = ?rr\n  ?Qr.name\n\nsub main()\n  print(f())\n', 'a view of a local, returned through a local view')
t('ret_local_loop', MARK, OWN, 'fun f() -> ?String\n  t = mk("t")\n  rs = mkrs(?t)\n  for r in ?rs\n    return ?Qr.name\n  "x"\n\nsub main()\n  print(f())\n', 'the same through a header')
t('drop_body_holder', MARK, OWN, 'obj G\n  s: ?String\n\n  drop(!@)\n    print("drop", @s)\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  r = ?rr\n  g = G(s: ?Qr.name)\n  rr = mkr("b", ?t)\n  print(g.s)\n', 'a holder with a drop body uses its views at its drop')
t('task_change', MARK, OWN, 't = mk("t")\nrr = mkr("a", ?t)\nr = ?rr\nj = work(?Qr.name)&\nrr = mkr("b", ?t)\nprint(>j)', 'a task holds its argument until `>j`')
t('task_ok', MARK, OK, 'fun f(r: ?R) -> Int\n  j = work(?Qr.name)&\n  >j\n\nsub main()\n  t = mk("t")\n  rr = mkr("abc", ?t)\n  print(f(?rr))\n', '4')
t('closure_change', MARK, OWN, 't = mk("t")\nrr = mkr("a", ?t)\nr = ?rr\nn = ?Qr.name\nc = |?n| n.len\nrr = mkr("b", ?t)\nprint(c())', 'a closure holds its view capture')
t('closure_ok', MARK, OK, 'fun f(r: ?R) -> Int\n  n = ?Qr.name\n  c = |?n| n.len\n  c()\n\nsub main()\n  t = mk("t")\n  rr = mkr("abc", ?t)\n  print(f(?rr))\n', '4')
t('closure_ret_field', MARK, OK, 'fun f(v: ?R) -> Int\n  c = |?v| ?Qv.name\n  c().len\n\nsub main()\n  t = mk("t")\n  rr = mkr("ab", ?t)\n  print(f(?rr))\n', 'a closure body returning a field of its captured view: 3')
# --- 3. Through handles and boxes: the handle keeps the value alive only while the holder does
t('handle_path_change', MARK, OWN, 'fun f(r: ?R) -> ?String\n  ?Qr.sh.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  k = f(?rr)\n  rr = mkr("b", ?t)\n  print(k)\n', 'a `*In` on the path: the view is of rr; reassigning rr drops the only count')
t('handle_path_clone', MARK, OWN, 'fun f(r: ?R) -> ?String\n  ?Qr.sh.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  h = +rr.sh\n  k = f(?rr)\n  rr = mkr("b", ?t)\n  print(k, h.n)\n', 'another count keeps the In alive, but the view is still rr\'s (spec item 5: the loan check is unchanged)')
t('handle_path_ok', MARK, OK, 'fun f(r: ?R) -> ?String\n  ?Qr.sh.name\n\nfun g(r: ?R) -> ?In\n  ?Qr.sh\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr), g(?rr).n)\n', 'sh! 3')
t('box_path_change', MARK, OWN, 'fun f(r: ?R) -> ?String\n  ?Qr.bx.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  k = f(?rr)\n  rr.bx = ^mki("new")\n  print(k)\n', 'a `^In` on the path: replacing the box drops what the view sees')
t('box_path_ok', MARK, OK, 'fun f(r: ?R) -> ?String\n  ?Qr.bx.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'bx!')
t('handle_local', MARK, MARK, 't = mk("t")\ns = *mki("s")\nk = s.name\nprint(k)', 'Q3; a local `*In` is a handle, not a read view: the path does not start at one', q='Q3', fix='?s.name')
t('box_local', MARK, MARK, 'b = ^mki("b")\nk = b.name\nprint(k)', 'a local `^In` is an owner', fix='?b.name')
t('weak_upgrade', MARK, MARK, 'a = *mki("a")\nw = ~a\nif *w as h\n  k = h.name\n  print(k)', '`*w as h` makes a new handle, an owner: no projection', fix='?h.name')
# --- 4. Cells
CS = 'obj CS\n  c: Cell[Int]\n  name: String\n\n'
t('cell_obj_field', MARK, OK, CS + 'fun f(s: ?CS) -> ?String\n  ?Qs.name\n\nsub main()\n  s = *CS(c: Cell(1), name: mk("cs"))\n  k = f(?s)\n  !s.c.set(4)\n  print(k, s.c.get())\n', 'Q5: is a field of an object holding a Cell "a path through a Cell"? Its name never changes; `!s.c.set` leaves s read-only', q='Q5')
t('cell_obj_self', MARK, OK, 'obj CS\n  c: Cell[Int]\n  name: String\n\n  fun nm(?@) -> ?String\n    ?Q@name\n\nsub main()\n  s = *CS(c: Cell(1), name: mk("cs"))\n  print(?s.nm())\n', 'Q5: `@` of a cell object\'s `?@` method', q='Q5')
t('cell_handle_reassign', MARK, OWN, CS + 'fun f(s: ?CS) -> ?String\n  ?Qs.name\n\nsub main()\n  s = *CS(c: Cell(1), name: mk("cs"))\n  k = f(?s)\n  s = *CS(c: Cell(2), name: mk("ds"))\n  print(k)\n', 'Q5; reassigning the handle while the view is used')
# --- 5. Plain data: copied, never a view (a wrong implementation rejects these)
t('plain_copy', OK, OK, 't = mk("t")\nrr = mkr("a", ?t)\nr = ?rr\nn = r.n\ni = r.inn.n\np = r.pt\nrr = mkr("b", ?t)\nrr.n = 9\nprint(n, i, p.x, p.y, rr.n)', 'copies: 5 3 1 2 9')
t('plain_copy_idv', OK, OK, 't = mk("t")\nrr = mkr("a", ?t)\nr = ?rr\nn = idv(r.n)\np = idv(r.pt)\nrr = mkr("b", ?t)\nprint(n, p.x)', 'T = Int and T = Pt: copies (5 1)')
t('plain_copy_arr', OK, OK, 't = mk("t")\nrr = mkr("a", ?t)\nr = ?rr\na = [r.n, r.pt.x, r.inn.n]\nrr = mkr("b", ?t)\nprint(a)', 'an array of Ints: [5, 1, 3]')
t('plain_q_view', OWN, OWN, 't = mk("t")\nrr = mkr("a", ?t)\nr = ?rr\nn = ?r.n\nrr.n = 9\nprint(n)', 'spec item 3: `?` on plain data still makes a view')
t('vfield_copy', REF, REF, 't = mk("tt")\nrr = mkr("a", ?t)\nr = ?rr\nk = r.hv\nrr = mkr("b", ?t)\nprint(k)', 'a read view field is copied: it views t, not rr (tt!)')
t('vfield_copy_t', OWN, OWN, 't = mk("tt")\nrr = mkr("a", ?t)\nr = ?rr\nk = r.hv\nclr(!t)\nprint(k)', 'the copied view views t, which changes')
# --- 6. Generics: one body, one verdict for every T; a `?Int` is a view
G = 'fun get[T](b: ?Box[T]) -> ?T\n  ?Qb.value\n\n'
t('gen_int_view', MARK, OK, G + 'sub main()\n  b = Box(value: 7)\n  x = get(?b)\n  b.value = 5\n  print(x, b.value)\n', 'a call\'s `?Int` result is copied out (CORE §4), so x is an Int: 7 5. Q7 asks whether the spec means this')
t('gen_int_copy', MARK, OK, G + 'sub main()\n  b = Box(value: 7)\n  x: Int = get(?b)\n  b.value = 5\n  print(x, b.value)\n', 'copied out where an Int is expected: 7 5')
t('gen_str', MARK, OK, G + 'sub main()\n  b = Box(value: mk("s"))\n  c = Box(value: mki("i"))\n  print(get(?b), get(?c).name)\n', 's! i!')
t('gen_str_change', MARK, OWN, G + 'sub main()\n  b = Box(value: mk("s"))\n  x = get(?b)\n  b = Box(value: mk("z"))\n  print(x)\n', 'the view of the String is b\'s')
t('gen_view_T', MARK, OK, G + 'sub main()\n  t = mk("t")\n  b = Box(value: ?t)\n  x = get(?b)\n  print(x)\n', 'T = ?String: a view of a view')
t('gen_view_T_repoint', MARK, REF, G + 'sub main()\n  t = mk("t")\n  b = Box(value: ?t)\n  x = get(?b)\n  b = Box(value: "z")\n  print(x)\n', 'T = ?String: the result is a view of b (a `??String`?) or of t (forwarded)? Q7', q='Q7')
t('gen_bind', MARK, OK, 'fun get[T](b: ?Box[T]) -> ?T\n  x = ?Qb.value\n  x\n\nsub main()\n  b = Box(value: 7)\n  c = Box(value: mk("s"))\n  print(get(?b), get(?c))\n', '`x = b.value` binds `x: ?T`: 7 s!')
t('gen_copyT', ANY, ANY, 'fun get[T](b: ?Box[T]) -> T\n  b.value\n\nsub main()\n  b = Box(value: 7)\n  print(get(?b))\n', 'an unbounded T expected: "copies a `T`: write `[T: Copy]`"; the rule adds nothing')
t('gen_copyC', OK, OK, 'fun get[T: Copy](b: ?Box[T]) -> T\n  x = b.value\n  x\n\nsub main()\n  b = Box(value: 7)\n  print(get(?b))\n', '7')
t('gen_idv_own', ANY, ANY, 't = mk("t")\nrr = mkr("a", ?t)\nr = ?rr\ns: String = idv(r.name)\nprint(s)', 'T = ?String, and a String expected: an error offering `+`', fix='+r.name')
# --- 7. Owner types are never made implicitly (spec item 6)
t('own_ret', ANY, ANY, 'fun f(r: ?R) -> String\n  r.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'an owner type expected: offers `+r.name`, not a `?`', fix='+r.name', nofix='`?r.name`')
t('own_decl', ANY, ANY, 'fun f(r: ?R) -> Int\n  s: String = r.name\n  s.len\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'offers `+r.name`, not `?r.name`', fix='+r.name', nofix='`?r.name`')
t('own_field', ANY, ANY, 'fun f(r: ?R) -> Int\n  i = In(name: r.name, n: 1)\n  i.n\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'a String field set from a view', fix='+r.name', nofix='`?r.name`')
t('own_push', ANY, ANY, 'fun f(r: ?R) -> Int\n  l = List[String]()\n  !l.push(r.inn.name)\n  l.len\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'a List[String] push', fix='+r.inn.name', nofix='`?r.inn.name`')
t('own_mixed_if', ANY, ANY, 'fun f(r: ?R) -> Int\n  k = r.name if yes() else mk("z")\n  k.len\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'a view and an owner in one value: no implicit view, no implicit clone')
t('own_mixed_arr', ANY, ANY, 'fun f(r: ?R) -> Int\n  a = [r.name, mk("z")]\n  a.len\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'an array of a view and an owner')
t('own_clone', OK, OK, 'fun f(r: ?R) -> String\n  +r.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  k = f(?rr)\n  rr = mkr("b", ?t)\n  print(k)\n', 'cloning stays written: a!')
# --- 8. Owners and write views keep the `?` (spec items 1, 2)
t('w_par', MARK, MARK, 'fun f(w: !R) -> ?String\n  w.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(!rr))\n', 'a write view parameter', line='w.name', fix='?w.name')
t('w_self', MARK, MARK, 'obj Q\n  name: String\n\n  fun f(!@) -> ?String\n    @name\n\nsub main()\n  q = Q(name: mk("q"))\n  print(!q.f())\n', '`@` of a `!@` method', line='@name', fix='?@name')
t('w_for', MARK, MARK, 't = mk("t")\nrs = mkrs(?t)\nk: ?String = "q"\nfor r in !rs\n  k = r.name\nprint(k)', '`for r in !rs`', line='k = r.name', fix='?r.name')
t('w_match', MARK, MARK, 'fun f(e: !ER) -> ?String\n  match !e\n    .has(r) => r.name\n    .no => "z"\n\nsub main()\n  t = mk("t")\n  e = ER.has(r: mkr("a", ?t))\n  print(f(!e))\n', '`match !e` payloads', line='.has(r) => r.name', fix='?r.name')
t('w_held', MARK, MARK, 't = mk("t")\nrr = mkr("a", ?t)\nhw = !rr\nk = hw.name\nprint(k)', 'a held write view', line='k = hw.name', fix='?hw.name')
t('w_held_hdr', MARK, MARK, 't = mk("t")\nrs = mkrs(?t)\nhw = !rs\nk: ?String = "q"\nfor r in hw\n  k = r.name\nprint(k)', 'a held write view given bare as a header\'s subject is only read: its names are new views (B+ clarification 4)', line='k = r.name')
t('w_view_field', OK, OK, 'fun f(w: !R) -> ?String\n  w.hv\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(!rr))\n', 'a read view field of a write view is copied, as today: t!')
t('w_holder_of_view', MARK, OK, 'fun f(w: !W) -> ?String\n  ?Qw.r.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  w = W(r: ?rr)\n  print(f(!w))\n', 'Q2: a path through a write view to an existing read view (`w.r`), then a field', q='Q2')
t('o_local', MARK, MARK, 't = mk("t")\nrr = mkr("a", ?t)\nk = rr.name\nprint(k)', 'a local owner', line='k = rr.name', fix='?rr.name')
t('o_for', MARK, MARK, 't = mk("t")\nrs = mkrs(?t)\nk: ?String = "q"\nfor r in rs\n  k = r.name\nprint(k)', 'a header over an owner read bare: its names are for use (B+)', line='k = r.name')
t('o_for_hq', MARK, OK, 't = mk("t")\nrs = mkrs(?t)\nk: ?String = "q"\nfor r in ?rs\n  k = ?Qr.name\nprint(k)', 'with the header\'s `?`, r is a view, and r.name one (B+ clarification 1 no longer bites): r1!')
t('o_call_bare', MARK, MARK, 't = mk("t")\nrs = mkrs(?t)\nk = first(rs).name\nprint(k)', 'Q1: a call given the owner bare; its result is a `?R`, but of an owner read with no `?`', q='Q1', line='k = first(rs).name')
t('o_call_q_outer', OK, OK, 't = mk("t")\nrs = mkrs(?t)\nk = ?first(rs).name\nprint(k)', 'Q1: today the outer `?` is enough (r0!); the rule as written makes the bare form this program', q='Q1')
t('o_call_q_outer_chg', OWN, OWN, 't = mk("t")\nrs = mkrs(?t)\nk = ?first(rs).name\n!rs.clear()\nprint(k)', 'the loan is kept either way')
t('o_pass_bare', MARK, MARK, 't = mk("t")\nrr = mkr("a", ?t)\nk = pass(rr).name\nprint(k)', 'Q1: as above, with a `?R` parameter', q='Q1', line='k = pass(rr).name')
t('o_hdr_call', MARK, MARK, 't = mk("t")\nrs = mkrs(?t)\nk: ?String = "q"\nfor x in first(rs).xs\n  k = x\nprint(k)', 'Q1: a header over a path from a call given an owner bare', q='Q1')
t('o_made_hdr', ANY, ANY, 'k: ?String = "q"\nmatch mki("m").name\n  "" => print("e")\n  v => k = ?v\nprint(k)', 'B+ h6: a value made in the header')
# --- 9. The changes the rule makes: realistic code
NODE = 'obj Node\n  val: String\n  next: (^Node)?\n\nfun chain() -> Node\n  c = Node(val: mk("c"), next: none)\n  b = Node(val: mk("b"), next: ^<c)\n  Node(val: mk("a"), next: ^<b)\n\n'
t('list_last', MARK, OK, NODE + 'fun last(n: ?Node) -> ?String\n  cur = n\n  while ?Qcur.next as nx\n    cur = nx\n  ?Qcur.val\n\nsub main()\n  l = chain()\n  print(last(?l))\n', 'walking a chain of boxes through views: c!')
t('list_last_change', MARK, OWN, NODE + 'fun last(n: ?Node) -> ?String\n  cur = n\n  while ?Qcur.next as nx\n    cur = nx\n  ?Qcur.val\n\nsub main()\n  l = chain()\n  k = last(?l)\n  l.next = none\n  print(k)\n', 'cutting the chain frees what k views')
t('list_count', OK, OK, NODE + 'fun count(n: ?Node) -> Int\n  c = 1\n  cur = n\n  while cur.next as nx\n    cur = ?nx\n    c += 1\n  c\n\nsub main()\n  l = chain()\n  print(count(?l))\n', 'uses only: 3')
t('nest_match', MARK, OK, 'fun f(r: ?R) -> ?String\n  match ?Qr.tk\n    .who(p) =>\n      match ?Qp.name\n        "" => "e"\n        w => w\n    _ => "num"\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'nested matches through a view: who!')
t('nest_payload_part', MARK, OK, 'fun f(r: ?R) -> ?String\n  match ?Qr.tk\n    .who(p) => ?Qp.name\n    _ => "num"\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'a part of a payload of a projected place: who!')
t('map_get', MARK, OK, 'fun f(r: ?R) -> ?String\n  ?Qr.m.get(1) ?? "none"\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'a call on a projected place, then `??` with a view fallback: m1!')
t('map_get_change', MARK, OWN, 'fun f(r: ?R) -> ?String\n  ?Qr.m.get(1) ?? "none"\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  k = f(?rr)\n  !rr.m.put(1, mk("new"))\n  print(k)\n', 'the map changes while the view is used')
t('fallback_local', MARK, OWN, 't = mk("t")\nrr = mkr("a", ?t)\nr = ?rr\nd = mk("d")\nk = ?Qr.m.get(2) ?? ?d\nd = mk("e")\nprint(k)', '`??` with a view of a local as the fallback: d is limited too')
t('fallback_local_ok', MARK, OK, 't = mk("t")\nrr = mkr("a", ?t)\nr = ?rr\nd = mk("d")\nk = ?Qr.m.get(2) ?? ?d\nprint(k)', 'd!')
t('slice_chain', MARK, OK, 'fun f(r: ?R) -> ?String\n  ?Qr.xs[1][1..]\n\nfun g(r: ?R) -> []String\n  ?Qr.xs[1..]\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr), g(?rr).len)\n', 'an index, then a text slice; a slice of a List field: 1! 1')
t('list_literal', MARK, OK, 'fun f(r: ?R) -> Int\n  a = [?Qr.name, ?Qr.inn.name, "lit"]\n  for z in a\n    print(z)\n  a.len\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'an array literal of views (spec says List[?String]: it is `[3]?String`; Q8): a! inn! lit 3', q='Q8')
t('list_literal_change', MARK, OWN, 't = mk("t")\nrr = mkr("a", ?t)\nr = ?rr\na = [?Qr.name, ?Qr.inn.name]\nrr = mkr("b", ?t)\nprint(a)', 'the array holds views of rr')
t('match_value', MARK, OK, 'fun f(r: ?R) -> ?String\n  match r.n\n    5 => ?Qr.name\n    _ => ?Qr.inn.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'a match\'s value: a!')
t('if_value', MARK, OK, 'fun f(r: ?R) -> ?String\n  k = ?Qr.name if yes() else ?Qr.inn.name\n  k\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr))\n', 'an if\'s value: a!')
t('self_chain', MARK, OK, 'obj Q\n  inn: In\n  xs: List[String]\n\n  fun g(?@) -> ?String\n    ?Q@inn.nam()\n\n  fun h(?@) -> ?String\n    ?Q@xs[0]\n\nsub main()\n  q = Q(inn: mki("i"), xs: List[String]())\n  !q.xs.push(mk("x"))\n  print(?q.g(), ?q.h())\n', 'a method through a projected place of `@`: i! x!')
t('self_chain_w', MARK, MARK, 'obj Q\n  inn: In\n\n  fun g(!@) -> ?String\n    @inn.nam()\n\nsub main()\n  q = Q(inn: mki("i"))\n  print(!q.g())\n', 'the same in a `!@` method', line='@inn.nam()', fix='?@inn.nam()')
t('flip3', MARK, MARK, 'obj Q\n  a: String\n  b: In\n  c: List[String]\n\n  fun g(!@) -> Int\n    x = @a\n    y = @b.name\n    z = @c[0]\n    print(x, y, z)\n    1\n\nsub main()\n  q = Q(a: mk("a"), b: mki("b"), c: List[String]())\n  !q.c.push(mk("c"))\n  print(!q.g())\n', '`?@` -> `!@`: three keeps, three reports, each offering `?x`', line='x = @a', nrep=3)
t('flip3_view', MARK, OK, 'obj Q\n  a: String\n  b: In\n  c: List[String]\n\n  fun g(?@) -> Int\n    x = ?Q@a\n    y = ?Q@b.name\n    z = ?Q@c[0]\n    print(x, y, z)\n    1\n\nsub main()\n  q = Q(a: mk("a"), b: mki("b"), c: List[String]())\n  !q.c.push(mk("c"))\n  print(q.g())\n', 'the same body with `?@`: a! b! c! 1')
t('qsilent', OK, OK, 'fun f(r: ?R) -> ?String\n  ?r.name\n\nfun g(r: ?R) -> ?String\n  x = ?r.inn\n  ?x.name\n\nsub main()\n  t = mk("t")\n  rr = mkr("a", ?t)\n  print(f(?rr), g(?rr))\n', 'spec item 4: `?` stays legal and silent: a! inn!')
with open(sys.argv[1], 'w') as f:
    for r in T: f.write(json.dumps(r) + '\n')
print(len(T), 'trap rows')
