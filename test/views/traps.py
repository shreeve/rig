#!/usr/bin/env python3
"""Hand-written traps for the generated ownership tests, in gen.py's row shape:

    test/views/traps.py OUT.jsonl            # write them, one JSON object a line

want is OK, MARK, OWN, ANY, AMB (no verdict is judged), or REF, as gen.py's are. Twins (tw_*) have no header: they ask
what the `keep` rule says of a place or a view, the rule the header names follow."""
import json, sys
PRE = '''obj P
  name: String
  n: Int

obj H
  hv: ?String

enum Tok
  name(s: String)
  who(p: P)
  num(n: Int)
  eof

fun mk() -> String
  String("alpha beta", " gamma delta epsilon")

fun mkp() -> P
  P(name: mk(), n: 7)

fun mkxs() -> List[String]
  x = List[String]()
  !x.push(mk())
  !x.push(mk())
  <x

fun mkps() -> List[P]
  x = List[P]()
  !x.push(mkp())
  !x.push(mkp())
  <x

fun mkxss() -> List[List[String]]
  x = List[List[String]]()
  !x.push(mkxs())
  !x.push(mkxs())
  <x

fun yes() -> Bool
  mk().len > 2

sub clr(t: !String)
  t = String("gone gone gone gone gone gone gone")

sub clx(x: !List[String])
  x = List[String]()

sub eats(t: String)
  _ = <t

fun tail(t: ?String) -> ?String
  ?t[1..]

fun topt(t: ?String) -> (?String)?
  return none if t.len == 0
  ?t[1..]

fun nm(p: ?P) -> ?String
  ?p.name

fun len(t: ?String) -> Int
  t.len

'''
T = []
def t(id, want, src, at=None, nrep=1):
    """want; `at`: text of the line the error should be on"""
    body = src.strip('\n') + '\n'
    if 'sub main()' not in body: body = 'sub main()\n' + ''.join('  ' + l + '\n' if l else '\n' for l in body.split('\n')[:-1])
    s = PRE + body; line = next((i for i, l in enumerate(s.split('\n'), 1) if at and l.strip() == at), None)
    T.append(dict(id='trap:' + id, fam='trap:' + id.split('#')[0], mark=id.split('#')[1] if '#' in id else '', want=want, line=line, fixes=[], cls='', src=s, nrep=nrep))
# 1. `?v` on a name that is re-pointed later: it must carry the loans v held then, not view the name
for m, a, b in (('-?', '?t', '?v'), ('?-', '?t', 'v'), ('??', '?t', '?v')):
    H = a if m[0] == '?' else 't'
    t(f'repoint_ok#{m}', 'OK', f't = mk()\nu = mk()\nkeep: ?String = "none"\nif topt({a if m[0] == "?" else "t"}) as v\n  w = ?v\n  keep = {b}\n  w = ?u\n  print(w)\nclr(!u)\nprint(keep)')
    t(f'repoint_own#{m}', 'OWN', f't = mk()\nu = mk()\nkeep: ?String = "none"\nif topt({a if m[0] == "?" else "t"}) as v\n  w = ?v\n  keep = {"?w" if b == "?v" else "w"}\n  w = ?u\n  print(w)\nclr(!t)\nprint(keep)')
t('repoint_name', 'OK', 't = mk()\nu = mk()\nv = ?t[1..]\nk = ?v\nv = ?u[1..]\nclr(!u) if v.len == 0\nprint(k, t.len)')
t('repoint_old', 'OWN', 't = mk()\nu = mk()\nv = ?t[1..]\nk = ?v\nv = ?u[1..]\nprint(v)\nclr(!t)\nprint(k)')
t('repoint_new', 'OK', 't = mk()\nu = mk()\nv = ?t[1..]\nk = ?v\nv = ?u[1..]\nprint(k)\nclr(!t)\nprint(v)')
t('repoint_new2', 'OWN', 't = mk()\nu = mk()\nv = ?t[1..]\nk = ?v\nv = ?u[1..]\nprint(k)\nclr(!u)\nprint(v)')
t('repoint_move', 'OWN', 't = mk()\nv = ?t[1..]\nk = ?v\nv = "x"\neats(<t)\nprint(k, v)')
t('repoint_loop', 'OK', 't = mk()\nv = ?t[0..]\nk: ?String = "q"\nfor _ in 0..2\n  print(k)\n  clr(!t)\n  v = ?t[1..]\n  k = ?v')
t('repoint_loop_ok', 'OK', 't = mk()\nv = ?t[0..]\nk: ?String = "q"\nfor _ in 0..2\n  k = ?v\n  v = ?k[1..]\nprint(k, v)\nclr(!t)')
t('param_repoint', 'OK', 'fun f(v: ?String, u: ?String) -> ?String\n  w = v\n  k = ?w\n  w = u\n  return ?k if w.len > 2\n  ?w\n\nsub main()\n  t = mk()\n  u = mk()\n  r = f(?t, ?u)\n  print(r)')
t('param_repoint_own', 'OWN', 'fun f(v: ?String, u: ?String) -> ?String\n  w = v\n  k = ?w\n  w = u\n  return ?k if w.len > 2\n  ?w\n\nsub main()\n  t = mk()\n  u = mk()\n  r = f(?t, ?u)\n  clr(!t)\n  print(r)')
t('repoint_scope', 'OWN', 'k: ?String = "q"\nif yes()\n  t = mk()\n  v = ?t[1..]\n  k = ?v\nprint(k)')
t('repoint_name_dies', 'OK', 't = mk()\nk: ?String = "q"\nif yes()\n  v = ?t[1..]\n  k = ?v\nprint(k)')
# 2. An array's own storage: the name holds the elements, so a view of them dies with the name
t('arr_slice_out', 'OWN', 'k: []Int = ?[0][0..]\nif yes()\n  a = [1, 2, 3]\n  v = ?a[0..]\n  k = ?v\nprint(k.len)')
t('arr_slice_out2', 'OWN', 'fun f() -> []Int\n  a = [1, 2, 3]\n  v = ?a[0..]\n  ?v\n\nsub main()\n  print(f())')
t('arr_slice_out3', 'OWN', 'fun f() -> []Int\n  a = [1, 2, 3]\n  match ?a\n    [_, ..rest] => return ?rest\n\nsub main()\n  print(f())')
t('arr_rest', 'OWN', 'a = [1, 2, 3]\nk: []Int = ?a[0..1]\nmatch a\n  [_, ..rest] =>\n    k = ?rest\na[1] = 9\nprint(k)')
t('arr_rest_ok', 'OK', 'a = [1, 2, 3]\nk: []Int = ?a[0..1]\nmatch a\n  [_, ..rest] =>\n    k = ?rest\nprint(k)\na[1] = 9')
t('arr_rest_bare', 'MARK', 'a = [1, 2, 3]\nk: []Int = ?a[0..1]\nmatch a\n  [_, ..rest] =>\n    k = rest\nprint(k)', 'k = rest')
t('arr_copy_then_view', 'OWN', 'fun f(a: ?[3]Int) -> []Int\n  b = [a[0], a[1], a[2]]\n  v = ?b[1..]\n  w = ?v\n  ?w\n\nsub main()\n  a = [1, 2, 3]\n  print(f(?a))')
t('arr_of_views', 'OWN', 't = mk()\na = [?t[0..], ?t[1..]]\nk: ?String = "q"\nfor x in a\n  k = x\nclr(!t)\nprint(k)')
t('arr_of_views_ok', 'OK', 't = mk()\nk: ?String = "q"\nif yes()\n  a = [?t[0..], ?t[1..]]\n  for x in a\n    k = x\nprint(k)')
t('arr_of_views_q', 'OK', 't = mk()\nk: ?String = "q"\nif yes()\n  a = [?t[0..], ?t[1..]]\n  for x in a\n    k = ?x\nprint(k)')
t('arr_of_views_headq', 'OK', 't = mk()\nk: ?String = "q"\nif yes()\n  a = [?t[0..], ?t[1..]]\n  for x in ?a\n    k = x\nprint(k)')
t('arr_strings', 'OWN', 'k: ?String = "q"\nif yes()\n  a = [mk(), mk()]\n  for x in ?a\n    k = x\nprint(k)')
t('arr_strings2', 'OK', 'a = [mk(), mk()]\nk: ?String = "q"\nfor x in ?a\n  k = x\nprint(k)')
t('arr_strings3', 'MARK', 'a = [mk(), mk()]\nk: ?String = "q"\nfor x in a\n  k = x\nprint(k)', 'k = x')
t('inline_name_text', 'OWN', 'fun f() -> ?String\n  s = String("short")\n  v = ?s[0..]\n  ?v\n\nsub main()\n  print(f())')
# 3. A loop over a local, returned
t('ret_local_headq', 'OWN', 'fun f() -> ?String\n  t = mkxs()\n  for x in ?t\n    return x\n  "q"\n\nsub main()\n  print(f())')
t('ret_local_keepq', 'OWN', 'fun f() -> ?String\n  t = mkxs()\n  for x in t\n    return ?x\n  "q"\n\nsub main()\n  print(f())')
t('ret_param', 'OK', 'fun f(t: ?List[String]) -> ?String\n  for x in t\n    return x\n  "q"\n\nsub main()\n  t = mkxs()\n  print(f(?t))')
t('ret_param_q', 'OK', 'fun f(t: ?List[String]) -> ?String\n  for x in ?t\n    return ?x\n  "q"\n\nsub main()\n  t = mkxs()\n  print(f(?t))')
t('ret_owned_param', 'OWN', 'fun f(t: List[String]) -> ?String\n  for x in ?t\n    return x\n  "q"\n\nsub main()\n  print(f(mkxs()))')
t('ret_taken', 'OWN', 'fun f(t: List[String]) -> ?String\n  for x in <t\n    return ?x\n  "q"\n\nsub main()\n  print(f(mkxs()))')
t('val_local_headq', 'OWN', 'k = if yes()\n  t = mkxs()\n  match ?t\n    [a, ..] => a\n    _ => "q"\nelse\n  "z"\nprint(k)')
t('ret_write_item', 'OK', 'fun f(t: !List[String]) -> ?String\n  for x in ?t\n    return x\n  "q"\n\nsub main()\n  t = mkxs()\n  r = f(!t)\n  print(r)')
t('ret_write_item_bare', 'MARK', 'fun f(t: !List[String]) -> ?String\n  for x in t\n    return x\n  "q"\n\nsub main()\n  t = mkxs()\n  r = f(!t)\n  print(r)', 'return x')
t('keep_write_item', 'OWN', 't = mkxs()\nk: ?String = "q"\nfor x in !t\n  clr(!x) if x.len > 100\n  k = ?x\n  clx(!t) if yes()\nprint(k)')
t('keep_write_item2', 'OWN', 't = mkxs()\nk: ?String = "q"\nfor x in !t\n  print(k)\n  k = ?x\nclx(!t)\nprint(k)')
t('keep_write_bare', 'MARK', 't = mkxs()\nk: ?String = "q"\nfor x in !t\n  k = x\nprint(k)', 'k = x')
t('write_item_changed', 'OWN', 't = mkxs()\nk: ?String = "q"\nfor x in !t\n  k = ?x\n  clr(!x)\n  print(k)')
t('write_as_part', 'OK', 'o: P? = mkp()\nif !o as w\n  r = ?w.name\n  print(r)')
t('write_as_part_own', 'OWN', 'o: P? = mkp()\nif !o as w\n  r = ?w.name\n  clr(!w.name)\n  print(r)')
# 4. Loop-carried keeps
for m, h, e in (('-?', 't', '?v'), ('?-', '?t', 'v')):
    t(f'carry_out#{m}', 'OWN', f't = mk()\nk: ?String = "q"\nfor i in 0..3\n  if topt({h}) as v\n    k = {e}\n  clr(!t) if i == 1\nprint(k)')
    t(f'carry_read#{m}', 'OWN', f't = mk()\nk: ?String = "q"\nfor i in 0..3\n  print(k, i)\n  clr(!t)\n  if topt({h}) as v\n    k = {e}')
    t(f'carry_reset#{m}', 'OK', f't = mk()\nk: ?String = "q"\nfor i in 0..3\n  if topt({h}) as v\n    k = {e}\n  print(k, i)\n  k = "q"\n  clr(!t)\nprint(k)')
    t(f'carry_two#{m}', 'OWN', f't = mk()\nbest: ?String = "q"\nif topt({h}) as v\n  cur: ?String = "q"\n  for _ in 0..2\n    best = cur\n    cur = {e}\nclr(!t)\nprint(best)')
    t(f'carry_two_ok#{m}', 'OK', f't = mk()\nbest: ?String = "q"\nif topt({h}) as v\n  cur: ?String = "q"\n  for _ in 0..2\n    best = cur\n    cur = {e}\nprint(best)\nclr(!t)')
    t(f'carry_break#{m}', 'OWN', f't = mk()\nk: ?String = "q"\nloop\n  if topt({h}) as v\n    k = {e}\n    break if yes()\n  clr(!t)\nclr(!t)\nprint(k)')
    t(f'carry_cont#{m}', 'OWN', f'ts = mkxs()\nk: ?String = "q"\nfor i in 0..2\n  for v in {h.replace("t", "ts")}\n    k = {e}\n    continue\n  clx(!ts) if i == 0\nprint(k)')
    t(f'carry_defer#{m}', 'OWN', f't = mk()\nk: ?String = "q"\ndefer print(k)\nif topt({h}) as v\n  k = {e}\nclr(!t)')
    t(f'while_next#{m}', 'OK', f't = mk()\nk: ?String = ?t[0..]\nn = 0\nwhile topt(k) as v\n  k = {e}\n  n += 1\nprint(n)\nclr(!t)')
t('loop_value#-?', 'OWN', 't = mk()\nk = loop\n  if topt(t) as v\n    break ?v\nclr(!t)\nprint(k)')
t('loop_value#?-', 'OWN', 't = mk()\nk = loop\n  if topt(?t) as v\n    break v\nclr(!t)\nprint(k)')
t('loop_value#--', 'MARK', 't = mk()\nk = loop\n  if topt(t) as v\n    break v\nprint(k)', 'break v')
# 5. A part of a name: over `?ps`, `x` is a read view, and so is `x.name` (the projection, CORE §2)
for m, h, e in (('--', 'ps', 'x.name'), ('-?', 'ps', '?x.name'), ('?-', '?ps', 'x.name'), ('??', '?ps', '?x.name')):
    t(f'part_fld#{m}', {'--': 'MARK'}.get(m, 'OK'), f'ps = mkps()\nk: ?String = "q"\nfor x in {h}\n  k = {e}\nprint(k)', f'k = {e}')
    t(f'part_fld_own#{m}', {'--': 'MARK'}.get(m, 'OWN'), f'ps = mkps()\nk: ?String = "q"\nfor x in {h}\n  k = {e}\nps = mkps()\nprint(k)', f'k = {e}')
    e2 = e.replace('x.name', 'x.name[1..4]')
    t(f'part_sl#{m}', {'--': 'MARK'}.get(m, 'OK'), f'ps = mkps()\nk: ?String = "q"\nfor x in {h}\n  k = {e2}\nprint(k)', f'k = {e2}')
    e3 = f'nm({"?" if m[1] == "?" else ""}x)'
    t(f'part_call#{m}', {'--': 'MARK'}.get(m, 'OK'), f'ps = mkps()\nk: ?String = "q"\nfor x in {h}\n  k = {e3}\nprint(k)', f'k = {e3}')
    e4 = f'tail({"?" if m[1] == "?" else ""}x.name)'
    t(f'part_call2#{m}', {'--': 'MARK'}.get(m, 'OK'), f'ps = mkps()\nk: ?String = "q"\nfor x in {h}\n  k = {e4}\nprint(k)', f'k = {e4}')
    e5 = e3.replace('nm', 'len').replace('x)', 'x.name)')
    t(f'part_plain#{m}', 'OK', f'ps = mkps()\nk = 0\nfor x in {h}\n  k = {e5}\nps = mkps()\nprint(k)')
t('part_n', 'OK', 'ps = mkps()\nk = 0\nfor x in ps\n  k = x.n\nps = mkps()\nprint(k)')
t('part_other_field', 'OK', 'p = mkp()\nk: ?String = "q"\nmatch p.name\n  "" => print("e")\n  v => k = ?v\np.n = 3\nprint(k, p.n)')
t('part_parent', 'OWN', 'p = mkp()\nk: ?String = "q"\nmatch p.name\n  "" => print("e")\n  v => k = ?v\np = mkp()\nprint(k, p.n)')
t('used_only', 'OK', 't = mkxs()\nn = 0\nfor x in t\n  n += x.len + tail(x).len + x[1..].len\n  print(x, x[1..], tail(x))\nt = mkxs()\nprint(n)')
t('clone_keep', 'OK', 't = mkxs()\nk = String()\nfor x in t\n  k = +x\nt = mkxs()\nprint(k)')
t('string_keep', 'OK', 't = mkxs()\nk = String()\nfor x in t\n  k = String(x[1..])\nt = mkxs()\nprint(k)')
t('compare', 'OK', 't = mkxs()\nk = false\nfor x in t\n  k = x == "q" or x[1..].starts_with("a")\nt = mkxs()\nprint(k)')
t('find_int', 'OK', 't = mkxs()\nk = 0\nfor x in t\n  k = x.split(" ").map(|w| w.len).max() ?? 0\nt = mkxs()\nprint(k)')
t('inner_name', 'MARK', 't = mkxs()\nfor x in t\n  w = x[1..]\n  print(w)', 'w = x[1..]')
t('inner_for', 'OK', 't = mkxs()\nfor x in t\n  for w in x.split(" ")\n    print(w)\nt = mkxs()\nprint(t.len)')
t('swallow', 'OK', 't = mkxs()\nfor x in t\n  _ = x[1..]\n  _ = tail(x)\nt = mkxs()\nprint(t.len)')
# 6. Tasks and closures
W = 'fun work(t: ?String) -> Int\n  t.len\n\nsub main()\n'
def w(id, want, src, at=None): t(id, want, W + ''.join('  ' + l + '\n' for l in src.split('\n')), at)
for m, h, e in (('--', 't', 'v'), ('-?', 't', '?v'), ('?-', '?t', 'v'), ('??', '?t', '?v')):
    k = {'--': 'MARK'}.get(m)
    w(f'task#{m}', k or 'OK', f't = mk()\nif topt({h}) as v\n  j = work({e})&\n  print(>j)', f'j = work({e})&')
    w(f'task_chg#{m}', k or 'OWN', f't = mk()\nif topt({h}) as v\n  j = work({e})&\n  clr(!t)\n  print(>j)', f'j = work({e})&')
    w(f'task_list#{m}', k or 'OWN', f't = mk()\njs = List[Task[Int]]()\nif topt({h}) as v\n  !js.push(work({e})&)\nclr(!t)\nfor j in <js\n  print(>j)', f'!js.push(work({e})&)')
    w(f'task_drop#{m}', k or 'OWN', f'js = List[Task[Int]]()\nif yes()\n  t = mk()\n  if topt({h}) as v\n    !js.push(work({e})&)\nprint(js.len)', f'!js.push(work({e})&)')
for h, want in (('t', 'OWN'), ('?t', 'OWN')):
    w(f'clo_out#{"?" if h[0] == "?" else "-"}?', want, f't = mk()\nif topt({h}) as v\n  f = |?v| v.len\n  clr(!t)\n  print(f())')
    w(f'clo_ok#{"?" if h[0] == "?" else "-"}?', 'OK', f't = mk()\nif topt({h}) as v\n  f = |?v| v.len\n  print(f())\n  g = |+v| v.len\n  print(g())\nclr(!t)')
w('clo_copy', 'OK', 't = mk()\nif topt(t) as v\n  g = |+v| v.len\n  print(g())')
w('clo_copy_own', 'OK', 't = mk()\nif topt(t) as v\n  g = |+v| v.len\n  clr(!t)\n  print(g())')
w('clo_arg', 'OK', 't = mkxs()\nn = 0\nfor x in t\n  n += t.map(|?x, q| q.len + x.len).sum()\nprint(n)')
# 7. Optionals and holders of views
t('opt_of_view', 'OK', 't = mk()\no: (?String)? = ?t\nk: ?String = "q"\nif o as v\n  k = v\no = none\nprint(k, o == none)')
t('opt_of_view_q', 'OK', 't = mk()\no: (?String)? = ?t\nk: ?String = "q"\nif o as v\n  k = ?v\no = none\nprint(k, o == none)')
t('opt_of_view_hq', 'OK', 't = mk()\no: (?String)? = ?t\nk: ?String = "q"\nif ?o as v\n  k = v\no = none\nprint(k, o == none)')
t('opt_of_view_own', 'OWN', 't = mk()\no: (?String)? = ?t\nk: ?String = "q"\nif o as v\n  k = ?v\no = none\nclr(!t)\nprint(k, o == none)')
t('opt_keep#--', 'MARK', 't = mk()\nko: (?String)? = none\nif topt(t) as v\n  ko = v\nprint(ko ?? "q")', 'ko = v')
t('opt_keep#-?', 'OWN', 't = mk()\nko: (?String)? = none\nif topt(t) as v\n  ko = ?v\nclr(!t)\nprint(ko ?? "q")')
t('opt_whole', 'OK', 't = mk()\nko = topt(?t)\nif ko as v\n  k = v\n  print(k)\nclr(!t)')
t('opt_owner_view', 'OK', 'o: String? = mk()\nr = ?o\nk: ?String = "q"\nif r as v\n  k = v\nprint(k)')
t('opt_owner_view_own', 'OWN', 'o: String? = mk()\nr = ?o\nk: ?String = "q"\nif r as v\n  k = v\no = none\nprint(k)')
t('fallback', 'MARK', 't = mk()\nk: ?String = "q"\nif topt(t) as v\n  k = v if yes() else "z"\nprint(k)', 'k = v if yes() else "z"')
t('fallback_q', 'OK', 't = mk()\nk: ?String = "q"\nif topt(t) as v\n  k = ?v if yes() else "z"\nprint(k)')
t('fallback_h', 'OK', 't = mk()\nk: ?String = "q"\nif topt(?t) as v\n  k = v if yes() else "z"\nprint(k)')
t('match_in_arm', 'MARK', 't = mk()\nk: ?String = "q"\nmatch t\n  "" => print("e")\n  v =>\n    k = match yes()\n      true => v\n      false => "z"\nprint(k)')
t('list_views', 'OK', 't = mk()\nvs = List[?String]()\n!vs.push(?t)\nk: ?String = "q"\nfor x in vs\n  k = x\n!vs.clear()\nprint(k)')
t('list_views_hq', 'OK', 't = mk()\nvs = List[?String]()\n!vs.push(?t)\nk: ?String = "q"\nfor x in ?vs\n  k = x\n!vs.clear()\nprint(k)')
t('list_views_kq', 'OK', 't = mk()\nvs = List[?String]()\n!vs.push(?t)\nk: ?String = "q"\nfor x in vs\n  k = ?x\n!vs.clear()\nprint(k)')
t('obj_field_view', 'OK', 't = mk()\nhs = List[H]()\n!hs.push(H(hv: ?t))\nk: ?String = "q"\nfor x in hs\n  k = x.hv\n!hs.clear()\nprint(k)')
t('obj_field_view_kq', 'OK', 't = mk()\nhs = List[H]()\n!hs.push(H(hv: ?t))\nk: ?String = "q"\nfor x in hs\n  k = ?x.hv\n!hs.clear()\nprint(k)')
t('obj_holder_self', 'OK', 't = mk()\nhs = List[H]()\n!hs.push(H(hv: ?t))\nk = H(hv: "q")\nfor x in hs\n  k = x\n!hs.clear()\nprint(k.hv)')
# 8. Generic bodies
G = 'fun pick[T](xs: ?List[T]) -> ?T\n  for x in xs\n    return BODY\n  panic("none")\n\nsub main()\n  t = mkxs()\n  print(pick(?t))\n  n = [1, 2]\n  l = List([4, 5])\n  print(pick(?l), n.len)\n'
t('gen_ret', 'OK', G.replace('BODY', 'x')); t('gen_ret_q', 'OK', G.replace('BODY', '?x')); t('gen_ret_hq', 'OK', G.replace('BODY', 'x').replace('in xs', 'in ?xs'))
G2 = 'sub show[T: Print](xs: List[T])\n  k = ?xs[0]\n  for x in HEAD\n    k = BODY\n  print(k)\n\nsub main()\n  show(mkxs())\n  show(List([4, 5]))\n'
for m, a, b, want in (('--', 'xs', 'x', 'MARK'), ('-?', 'xs', '?x', 'OK'), ('?-', '?xs', 'x', 'OK'), ('??', '?xs', '?x', 'OK')): t(f'gen_keep#{m}', want, G2.replace('HEAD', a).replace('BODY', b), f'k = {b}')
G3 = 'fun get[T](o: ?(T?)) -> ?T\n  if o as v\n    return BODY\n  panic("none")\n\nsub main()\n  o: String? = mk()\n  print(get(?o))\n  i: Int? = 3\n  print(get(?i))\n'
t('gen_opt', 'OK', G3.replace('BODY', 'v')); t('gen_opt_q', 'OK', G3.replace('BODY', '?v'))
G4 = 'fun last[T: Copy](xs: List[T], d: T) -> T\n  k = d\n  for x in xs\n    k = x\n  k\n\nsub main()\n  print(last(List([4, 5]), 1))\n  t = mk()\n  l = List[?String]()\n  !l.push(?t)\n  r = last(<l, "q")\n  print(r)\n'
t('gen_copy', 'OK', G4)
# 9. Nested matches, a view found through two of them
N = 'enum Item\n  named(n: String)\n  other\n\nenum Out\n  open(item: Item)\n  shut\n\nfun f(t: ?Out) -> ?String\n  match HEAD\n    .open(item) =>\n      match IN\n        .named(n) => return BODY\n        .other => return "z"\n    .shut => return "z"\n\nsub main()\n  t = Out.open(item: Item.named(n: mk()))\n  r = f(?t)\n  print(r)\n'
for i, (a, b, c) in enumerate((('t', 'item', 'n'), ('t', 'item', '?n'), ('t', '?item', 'n'), ('?t', 'item', 'n'), ('?t', '?item', '?n'))): t(f'nest_ret{i}', 'OK', N.replace('HEAD', a).replace('IN\n', b + '\n').replace('BODY', c))
t('nest_val', 'OK', N.replace('HEAD', 't').replace('IN\n', 'item\n').replace('BODY', 'n').replace('return ', '', 0))
t('nest_local', 'OWN', N.replace('t: ?Out', 't: Out').replace('HEAD', 't').replace('IN\n', 'item\n').replace('BODY', '?n').replace('r = f(?t)', 'r = f(<t)'))
# 10. Reports: one a keep, not one an arm
t('arms', 'MARK', 't = mkxs()\nk: ?String = "q"\nmatch t\n  [a] => k = a\n  [a, _] => k = a\n  [a, _, ..] => k = a\n  _ => print("o")\nprint(k)', nrep=3)
t('alts', 'MARK', 'enum V\n  a(s: String)\n  b(s: String)\n\nsub main()\n  t = V.a(s: mk())\n  k: ?String = "q"\n  match t\n    .a(s), .b(s) => k = s\n  print(k)\n', 'k = s')
t('two_keeps', 'MARK', 't = mk()\nk: ?String = "q"\nj: ?String = "q"\nif topt(t) as v\n  k = v\n  j = v\nprint(k, j)', nrep=2)
t('guard_keep', 'OK', 't = mk()\nk: ?String = "q"\nmatch t\n  v if v.len > 3 => k = ?v\n  _ => print("o")\nprint(k)')
t('mixed_arms', 'MARK', 'tk = Tok.name(s: mk())\nk: ?String = "q"\nn = 0\nmatch tk\n  .name(s) => k = s\n  .num(i) => n = i\n  _ => print("o")\nprint(k, n)', 'k = s')
t('mixed_ret_plain', 'OK', 'fun f(o: ?(Int?)) -> Int\n  if o as v\n    return v\n  0\n\nsub main()\n  o: Int? = 4\n  print(f(?o))')
# 11. `?` on plain data makes a view
t('plain_view_own', 'OWN', 'o: Int? = 4\nif o as v\n  k = ?v\n  print(k)\n  ns = List[Int]()\n  a = 1\n  b = ?a\n  a = 2\n  print(b, ns.len)')
t('plain_ret_view', 'OWN', 'fun f() -> ?Int\n  ns = List([1, 2])\n  for x in ns\n    return ?x\n  panic("q")\n\nsub main()\n  print(f())')
t('plain_copy_param', 'OK', 'k = 0\nns = List([1, 2])\nfor x in ?ns\n  k = x\n!ns.push(3)\nprint(k)')
# 12. A value made in the header (not this change; H6 reads freed memory on the base)
t('made_whole', 'ANY', 'k: ?String = "q"\nmatch mk()\n  "" => print("e")\n  v => k = ?v\nprint(k)')
for i, b in enumerate(('v', '?v', '?v[1..]', 'tail(?v)')): t(f'made_part{i}', 'ANY', f'k: ?String = "q"\nmatch mkp().name\n  "" => print("e")\n  v => k = {b}\nprint(k)')
t('made_elem', 'ANY', 'k: ?String = "q"\nmatch mkxs()[0]\n  "" => print("e")\n  v => k = ?v\nprint(k)')
t('made_headq', 'ANY', 'k: ?String = "q"\nmatch ?mkp().name\n  "" => print("e")\n  v => k = v\nprint(k)')
t('made_use', 'OK', 'match mkp().name\n  "" => print("e")\n  v => print(v, v[1..])')
# 13. self: in a `?@` method `@xs` is a read view (the projection, CORE §2); in a `!@` method it is not
S = 'obj Box\n  name: String\n  tk: Tok\n  xs: List[String]\n\n  fun f(?@) -> ?String\nBODY    "q"\n\nsub main()\n  b = Box(name: mk(), tk: Tok.name(s: mk()), xs: mkxs())\n  r = ?b.f()\n  print(r)\n'
def s(id, want, b, at=None): t(id, want, S.replace('BODY', ''.join('    ' + l + '\n' for l in b.split('\n'))), at)
s('self_fld#--', 'OK', 'match @tk\n  .name(s) => return s\n  _ => print("o")', '.name(s) => return s'); s('self_fld#-?', 'OK', 'match @tk\n  .name(s) => return ?s\n  _ => print("o")'); s('self_fld#?-', 'OK', 'match ?@tk\n  .name(s) => return s\n  _ => print("o")')
s('self_for#--', 'OK', 'for x in @xs\n  return x', 'return x'); s('self_for#-?', 'OK', 'for x in @xs\n  return ?x'); s('self_for#?-', 'OK', 'for x in ?@xs\n  return x')
s('self_lines', 'OK', 'for x in @name.lines()\n  return x', 'return x'); s('self_lines_q', 'OK', 'for x in ?@name.lines()\n  return x')
t('self_whole', 'OK', 'enum V\n  a(s: String)\n  z\n\n  fun f(?@) -> ?String\n    match @\n      .a(s) => return s\n      .z => return "q"\n\nsub main()\n  v = V.a(s: mk())\n  r = ?v.f()\n  print(r)\n')
t('self_write', 'MARK', 'obj Box\n  xs: List[String]\n\n  fun f(!@) -> ?String\n    for x in @xs\n      return x\n    "q"\n\nsub main()\n  b = Box(xs: mkxs())\n  r = !b.f()\n  print(r)\n')
# 14. Twins: no header
# A place reached through a read view is one (the projection, CORE §2); through a write view it takes its `?`.
TW = dict.fromkeys('write_text_b write_fld_b'.split(), 'MARK')
def tw(id, sig, e, ty='?String', arg=None): t('tw_' + id, TW.get(id, 'OK'), f'sub g({sig})\n  k = {e}\n  print(k)\n\nsub main()\n  ps = mkps()\n  xs = mkxs()\n  xss = mkxss()\n  h = H(hv: ?xs[0])\n  print(ps.len, xs.len, xss.len, h.hv)\n  g({arg})\n', f'k = {e}')
for q in ('', '?'):
    n = 'q' if q else 'b'
    tw(f'view_text_{n}', 'v: ?String', f'{q}v', arg='?xs[0]'); tw(f'view_sl_{n}', 'v: ?String', f'{q}v[1..]', arg='?xs[0]'); tw(f'view_call_{n}', 'v: ?String', f'tail({q}v)', arg='?xs[0]'); tw(f'view_trim_{n}', 'v: ?String', f'{q}v.trim()', arg='?xs[0]')
    tw(f'view_fld_{n}', 'p: ?P', f'{q}p.name', arg='?ps[0]'); tw(f'view_fsl_{n}', 'p: ?P', f'{q}p.name[1..]', arg='?ps[0]'); tw(f'view_nm_{n}', 'p: ?P', f'nm({q}p)', arg='?ps[0]')
    tw(f'view_idx_{n}', 'l: []String', f'{q}l[0]', arg='?xs[0..]'); tw(f'view_lidx_{n}', 'l: ?List[String]', f'{q}l[0]', arg='?xs'); tw(f'view_lsub_{n}', 'l: ?List[String]', f'{q}l[0..]', arg='?xs'); tw(f'view_ssub_{n}', 'l: []String', f'{q}l[0..]', arg='?xs[0..]')
    tw(f'holder_fld_{n}', 'h: ?H', f'{q}h.hv', arg='?h'); tw(f'write_text_{n}', 'w: !String', f'{q}w[1..]', arg='!xs[0]'); tw(f'write_fld_{n}', 'w: !P', f'{q}w.name', arg='!ps[0]')
# 15. The class of H6: a part of a value made in the header, kept past it; and shapes near it that are safe
M = '''obj Q
  p: P
  xs: List[String]

  fun nam(?@) -> ?String
    ?@p.name

  fun first(?@) -> (?String)?
    return none if @xs.len == 0
    ?@xs[0]

obj V
  hv: ?String

  fun get(?@) -> ?String
    @hv

fun mkq() -> Q
  Q(p: mkp(), xs: mkxs())

fun mkv(t: ?String) -> V
  V(hv: t)

fun two(a: ?String, b: ?String) -> ?String
  return a if a.len > 99
  ?b[1..]

fun one(a: ?String, b: ?String) -> ?String
  print(b.len)
  ?a[1..]

fun mko() -> P?
  mkp()

fun mkr() -> P!
  mkp()

fun mktok() -> Tok
  Tok.who(p: mkp())

'''
def m(id, want, src): t('h6_' + id, want, M + ('sub main()\n' + ''.join('  ' + l + '\n' for l in src.split('\n')) if 'sub main' not in src else src))
K = 'k: ?String = "q"\n'
for i, x in enumerate(('mkq().p.name', 'mkq().xs[0]', 'mkq().nam()', 'mkq().xs[0][1..]', 'mkq().p.name.trim()', 'nm(?mkq().p)', 'tail(mkq().nam())', 'mkps()[0].name', 'mkps()[0].name[2..]', 'mkxss()[0][1]', 'hdx(mkxss()[0])', 'two(t, mk())', 'two(mkp().name, t)', '(mko() ?? mkp()).name', '(mko() ?? <p).name', '(if yes() then mkp() else mkp()).name')):
    if 'hdx' in x or 'then' in x: continue
    P0 = 't = mk()\np = mkp()\n' + K
    for j, e in enumerate(('v', '?v', '?v[1..]', 'tail(?v)')): m(f'match{i}_{j}', 'ANY', f'{P0}match {x}\n  "" => print("e")\n  v => k = {e}\nprint(k, t.len)')
    for j, e in enumerate(('v', '?v', '?v[1..]')): m(f'matchq{i}_{j}', 'ANY', f'{P0}match ?{x}\n  "" => print("e")\n  v => k = {e}\nprint(k, t.len)')
    m(f'wordsq{i}', 'ANY', f'{P0}for v in ?{x}.split(" ")\n  k = v\nprint(k, t.len)'); m(f'toptq{i}', 'ANY', f'{P0}if topt(?{x}) as v\n  k = v\nprint(k, t.len)')
    m(f'use{i}', 'REF', f't = mk()\np = mkp()\nmatch {x}\n  "" => print("e")\n  v => print(v, v[1..])\nprint(t.len)')
    m(f'inb{i}', 'REF', f't = mk()\np = mkp()\nmatch {x}\n  "" => print("e")\n  v =>\n    w = ?v[1..]\n    s = mk()\n    print(w, s)\nprint(t.len)')
    m(f'val{i}', 'ANY', f't = mk()\np = mkp()\nk = match {x}\n  "" => "e"\n  v => ?v\nprint(k, t.len)')
    m(f'ret{i}', 'ANY', f'fun f(t: ?String, p: P) -> ?String\n  match {x}\n    "" => "e"\n    v => ?v\n\nsub main()\n  t = mk()\n  r = f(?t, mkp())\n  print(r)\n')
    m(f'words{i}', 'ANY', f'{P0}for v in {x}.split(" ")\n  k = ?v\nprint(k, t.len)')
    m(f'topt{i}', 'ANY', f'{P0}if topt({x}) as v\n  k = ?v\nprint(k, t.len)')
    m(f'wtopt{i}', 'ANY', f'{P0}while topt({x}) as v\n  k = ?v\n  break\nprint(k, t.len)')
    m(f'once{i}', 'ANY', f'{P0}if {x}.split_once(" ") as a, b\n  k = ?b\n  print(a)\nprint(k, t.len)')
for i, (h, n) in enumerate((('match mkq().p', 'v.name'), ('match mkps()[0]', 'v.name'), ('match mkq().xs', 'v[0]'))): m(f'bind{i}', 'ANY', f'{K}{h}\n  v => k = ?{n}\nprint(k)')
m('try', 'ANY', 'fun f() -> String!\n  k: ?String = "q"\n  match mkr()!.name\n    "" => print("e")\n    v => k = ?v\n  String(k)\n\nsub main()\n  print(f() ?? String("bad"))\n')
m('first', 'ANY', K + 'if mkq().first() as v\n  k = ?v\nprint(k)'); m('first_w', 'ANY', K + 'while mkq().first() as v\n  k = ?v\n  break\nprint(k)')
m('matches', 'ANY', K + 'if mkq().p.name matches v if v.len > 2\n  k = ?v\nprint(k)'); m('pay_part', 'ANY', K + 'match mktok()\n  .who(p) =>\n    match p.name\n      "" => print("e")\n      v => k = ?v\n  _ => print("o")\nprint(k)')
m('rest', 'ANY', K + 'match mkq().xs\n  [_, ..r] => k = ?r[0]\n  _ => print("o")\nprint(k)'); m('elem', 'ANY', K + 'match mkq().xs\n  [a, ..] => k = ?a\n  _ => print("o")\nprint(k)')
m('for_part', 'ANY', K + 'for x in mkq().xs\n  k = ?x\nprint(k)'); m('for_slice', 'ANY', K + 'for x in mkq().xs[0..]\n  k = ?x\nprint(k)'); m('for_chain', 'ANY', K + 'for x in mkq().xs.filter(|q| q.len > 1)\n  k = ?x\nprint(k)')
m('for_item', 'ANY', K + 'for x in mkps()\n  match x.name\n    "" => print("e")\n    v => k = ?v\nprint(k)')
m('push', 'ANY', 'l = List[?String]()\nmatch mkq().p.name\n  "" => print("e")\n  v => !l.push(?v)\nfor q in l\n  print(q)'); m('task', 'ANY', 'js = List[Task[Int]]()\nmatch mkq().p.name\n  "" => print("e")\n  v => !js.push(len(?v)&)\ns = mk()\nfor j in <js\n  print(>j, s.len)')
m('clo', 'ANY', 'f = || 0\nmatch mkq().p.name\n  "" => print("e")\n  v => f = |?v| v.len\nprint(f())')
m('plain_if', 'ANY', K + 'k = if yes()\n  ?mkp().name\nelse\n  "z"\nprint(k)'); m('plain', 'ANY', 'k = ?mkp().name\nprint(k)')
# safe: a made index, a made argument the result does not hold, a made holder of existing views, plain data, a clone, a move
P1 = 't = mk()\nxs = mkxs()\n' + K
m('ok_index', 'OK', P1 + 'match xs[mkxs().len - 1]\n  "" => print("e")\n  v => k = ?v\nprint(k, t.len)'); m('ok_one', 'ANY', P1 + 'match one(t, mk())\n  "" => print("e")\n  v => k = ?v\nprint(k)')
m('ok_index_own', 'OWN', P1 + 'match xs[mkxs().len - 1]\n  "" => print("e")\n  v => k = ?v\nclx(!xs)\nprint(k, t.len)')
for j, (x, w) in enumerate((('mkv(?t).hv', 'v'), ('mkv(?t).hv', '?v'), ('mkv(?t).get()', 'v'), ('V(hv: ?t).hv', 'v'), ('V(hv: ?t).hv[1..]', 'v'), ('tail(V(hv: ?t).hv)', 'v'))):
    m(f'ok_holder{j}', 'OK', P1 + f'match {x}\n  "" => print("e")\n  v => k = {w}\nprint(k)'); m(f'ok_holder_own{j}', 'OWN', P1 + f'match {x}\n  "" => print("e")\n  v => k = {w}\nclr(!t)\nprint(k)')
m('ok_int', 'OK', 'k = 0\nif mko() as p\n  k = p.n\nprint(k)'); m('ok_int2', 'REF', 'k = 0\nmatch mkq().p.n\n  0 => print("z")\n  n => k = n\nprint(k)'); m('ok_clone', 'OK', 'k = String()\nmatch mkq().p.name\n  "" => print("e")\n  v => k = +v\nprint(k)')
m('ok_taken', 'OK', 'k = String()\nif mko() as p\n  k = <p.name\nprint(k)'); m('ok_text', 'OK', K + 'match "a b c"\n  "" => print("e")\n  v => k = v\nprint(k)')
m('ok_lit', 'REF', K + 'for v in "a b c".split(" ")\n  k = v\nprint(k)')
# 16. Held write views given bare, `!` headers
m('held_use', 'REF', 'o: String? = mk()\nhw = !o\nif hw as v\n  print(v)'); m('held_keep', 'OK', 'xs = mkxs()\nhw = !xs\n' + K + 'for v in hw\n  k = ?v\nprint(k)'); m('held_bare', 'MARK', 'xs = mkxs()\nhw = !xs\n' + K + 'for v in hw\n  k = v\nprint(k)')
m('held_change', 'OWN', 'xs = mkxs()\nhw = !xs\n' + K + 'for v in hw\n  k = ?v\nclx(!hw)\nprint(k)'); m('held_change2', 'OWN', 'xs = mkxs()\nhw = !xs\n' + K + 'for v in ?hw\n  k = v\n!hw.push(mk())\nprint(k)')
# 17. `?r` of a held write slice carries the slice's loans: the base lets go of them (h/b/slice.rig)
U = 'sub usev(v: []String)\n  print(v.len)\n  for q in v\n    print(q)\n\nsub main()\n  xs = mkxs()\n'
def sl(id, want, src): t('wslice_' + id, want, U + ''.join('  ' + l + '\n' for l in src.split('\n')))
for n, act in (('chg', 'clx(!xs)'), ('re', 'xs = mkxs()'), ('mv', 'a = <xs\nprint(a.len)'), ('push', '!xs.push(mk())')):
    sl(f'let_{n}', 'OWN', f'r = !xs[0..]\nk = ?r\n{act}\nusev(k)'); sl(f'part_{n}', 'OWN', f'r = !xs[0..]\nk = ?r[0..]\n{act}\nusev(k)'); sl(f'item_{n}', 'OWN', f'r = !xs[0..]\nk = ?r[0]\n{act}\nprint(k)')
    a2 = act.replace('\n', '\n    '); sl(f'rest_{n}', 'OWN', f'match !xs\n  [_, ..r] =>\n    k = ?r\n    {a2}\n    usev(k)\n  _ => print("o")')
sl('out', 'OWN', 'd = mkxs()\nk: []String = ?d[0..]\nmatch !xs\n  [_, ..r] => k = ?r\n  _ => print("o")\nclx(!xs)\nusev(k)')
sl('ok', 'OK', 'r = !xs[0..]\nk = ?r\nusev(k)\nclx(!xs)'); sl('rest_ok', 'OK', 'match !xs\n  [_, ..r] =>\n    k = ?r\n    usev(k)\n  _ => print("o")\nclx(!xs)')
t('wslice_ret', 'OWN', 'fun f() -> []String\n  xs = mkxs()\n  r = !xs[0..]\n  ?r\n\nsub main()\n  print(f().len)')
t('wslice_param', 'OWN', 'fun f(r: ![]String) -> []String\n  k = ?r\n  k\n\nsub main()\n  xs = mkxs()\n  k = f(!xs[0..])\n  clx(!xs)\n  print(k[0])')
# 18. A call or method through a `?T` result of a value made in the statement: the value dies at its end, so nothing
# read through it may be kept (the 0.7.3 projection review's uaf traps). v0.7.2 accepted 6 and read freed memory:
# first_mth, first_get, first_getq, push_mth, and both pass_inn_nam. It already rejected the other 7, pass_mth and both
# pass_fld, pass_idx and pass_hdr, which the projection rule must keep rejected. Each wants OWN, the
# temporary's loan ("a view of the temporary ... outlives its statement"), but for 4 another rule rejects first, so
# they want ANY: pass_fld#- and pass_idx#- the copy rule (an owned `String` kept by `=` takes `+` or `?`), and both
# pass_hdr the loop rule (a `for` over a part of a value made in the header binds the value to a name first).
F = '''obj In
  name: String
  n: Int

  fun nam(?@) -> ?String
    ?@name

obj R
  name: String
  inn: In
  ins: List[In]
  xs: List[String]
  hv: ?String
  m: Map[Int, String]

fun mki() -> In
  In(name: mk(), n: 3)

fun mkr(t: ?String) -> R
  ins = List[In]()
  !ins.push(mki())
  m = Map[Int, String]()
  !m.put(1, mk())
  R(name: mk(), inn: mki(), ins: <ins, xs: mkxs(), hv: t, m: <m)

fun mkrs(t: ?String) -> List[R]
  x = List[R]()
  !x.push(mkr(t))
  !x.push(mkr(t))
  <x

fun first(rs: ?List[R]) -> ?R
  ?rs[0]

fun pass(r: ?R) -> ?R
  r

fun passi(i: ?In) -> ?In
  i

'''
def u(id, src, want='OWN'): t('uaf_' + id, want, F + 'sub main()\n' + ''.join('  ' + l + '\n' for l in src.split('\n')))
u('pass_mth', 'k = passi(mki()).nam()\nprint(k)')
u('first_mth', 't = mk()\nk = first(mkrs(?t)).inn.nam()\nprint(k)')
u('first_get', 't = mk()\nk = first(mkrs(?t)).m.get(1) ?? "none"\nprint(k)')
u('first_getq', 't = mk()\nk = ?first(mkrs(?t)).m.get(1) ?? "none"\nprint(k)')
u('push_mth', 't = mk()\nl = List[?String]()\n!l.push(first(mkrs(?t)).inn.nam())\nfor z in l\n  print(z)')
for m in ('-', '?'):
    q = m.replace('-', '')
    u(f'pass_fld#{m}', f't = mk()\nk = {q}pass(mkr(?t)).name\nprint(k)', 'ANY' if m == '-' else 'OWN')
    u(f'pass_inn_nam#{m}', f't = mk()\nk = {q}pass(mkr(?t)).inn.nam()\nprint(k)')
    u(f'pass_hdr#{m}', f't = mk()\nk: ?String = "q"\nfor x in {q}pass(mkr(?t)).xs\n  k = x\nprint(k)', 'ANY')
    u(f'pass_idx#{m}', f't = mk()\nk = {q}first(mkrs(?t)).ins[0].name\nprint(k)', 'ANY' if m == '-' else 'OWN')
# safe: each used in its statement, kept through a value a name holds, and a view the temporary carries (of `t`) kept
t('uaf_ok_use', 'OK', F + 'sub main()\n  t = mk()\n  print(passi(mki()).nam())\n  print(first(mkrs(?t)).inn.nam())\n  print(first(mkrs(?t)).m.get(1) ?? "none")\n  print(pass(mkr(?t)).name, first(mkrs(?t)).ins[0].name)\n')
t('uaf_ok_hv', 'OK', F + 'sub main()\n  t = mk()\n  k = first(mkrs(?t)).hv\n  print(k)\n')
t('uaf_ok_named', 'OK', F + 'sub main()\n  t = mk()\n  rs = mkrs(?t)\n  k = first(?rs).inn.nam()\n  j = first(?rs).m.get(1) ?? "none"\n  r = mkr(?t)\n  i = pass(?r).inn.nam()\n  for x in pass(?r).xs\n    i = x\n  print(k, j, i, pass(?r).name)\n')
# 19. 0.7.6 PR C, `?match` (the soundness panel's traps): the leaf walk (a `break` in a `?match` arm is a jump for
# it and a leaf of the loop around it, never viewed) and a double view (a leaf already `?t`, a nested `?match`, and
# `?match ?r`: no leaf viewed twice); with each, the owner changed while the kept view is used
L = 't = mk()\nu = mk()\nn = 1\n'
t('pc_leaf', 'OK', L + 'x = loop\n  k = ?match n\n    1 => t\n    _ => break +u\n  print(k)\n  n += 1\nclr(!u)\nprint(x)')
t('pc_leaf_own', 'OWN', L + 'x = loop\n  k = ?match n\n    1 => t\n    _ => break ?u\n  print(k)\n  n += 1\nclr(!u)\nprint(x)', 'clr(!u)')
t('pc_double', 'OK', L + 'k = ?match n\n  1 => ?t\n  _ => ?match n + 1\n    2 => u\n    _ => ?t\nprint(k)')
t('pc_double_own', 'OWN', L + 'k = ?match n\n  1 => ?t\n  _ => ?match n + 1\n    2 => u\n    _ => ?t\nclr(!t)\nprint(k)', 'clr(!t)')
t('pc_double_sub', 'OK', 't = mk()\ntok = Tok.name(s: mk())\nk = ?match ?tok\n  .name(s) => s\n  _ => t\nprint(k)')
def rows():
    """Every trap, in gen.py's row shape."""
    return list(T)
if __name__ == '__main__':
    with open(sys.argv[1], 'w') as f:
        for r in T: f.write(json.dumps(r) + '\n')
    print(len(T), 'traps')
