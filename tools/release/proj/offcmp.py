#!/usr/bin/env python3
"""offcmp.py corpus CORPUS BASE.res HEAD.res CHANGED | rows TREE DIR | plan DIR GONE SHARD... | views DIR CHANGED SHARD...:
ruleoff.sh's comparisons. Each program that differs is printed with both sides; exit 1 when one does and CHANGED does not list it
(`changed`, beside this, whose head gives a line's form), or when a row, a program or a shard is missing.

A views-full program is held base against head when the base's own tree generates it, by its name or by its text (it may have
been renamed), and otherwise (it is new) head with the projection off against head with it on. A finding that names a family is
held both ways when the family has both kinds. Only the two trees decide which: never what a compiler says of a program, so one that
stops parsing is a difference.
  rows   writes every program TREE's test/views generates to DIR/programs
  plan   splits them (DIR/base/programs, DIR/head/programs), names the new ones, writes the shards that hold them to DIR/on.shards,
         and fails for a program of the base that head's tree no longer has as it was, unless the file GONE lists it with a reason
  views  compares the findings: DIR/ARM/out/full, ARM being base and head (both off) and on (head)"""
import collections, gzip, json, os, shutil, sys, zlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def said(e):
    """One line for a verdict: chk.py's list of [line:col, message], empty when the program is accepted."""
    if e is None: return 'no verdict'
    return 'accepted' if not e else 'rejected: ' + ' | '.join(f'{x[0]} {" ".join(str(x[1]).split())}' for x in e)


REJECTS = {'3', '4', '5', '6', '7', '8', '9', 'ostrict'}  # the classes of views.py that only a rejected program has: no safety class


def reviewed(changed, half):
    """CHANGED's lines for `half`, `views` (a line that begins so) or `corpus` (any other): {ID: [OLD, NEW, ANSWER]}, and whether
    one is bad."""
    out, bad = {}, 0
    for l in open(changed):
        l = l.strip(); mine = 'views' if l.startswith('views ') else 'corpus'
        if not l or l.startswith('#') or mine != half: continue
        why, _, answer = l.removeprefix('views ').partition(' => '); w = why.split(None, 3)
        if half == 'views': form = 'views ID OLD NEW REASON => ANSWER`, each a class only a rejected program has, or `-'; ok = lambda c: c == '-' or set(c.split(',')) <= REJECTS
        else: form = 'ID OWN|MARK OWN|MARK REASON => ANSWER` or `ID MARK OK REASON => accepted'; ok = lambda c: c in ('OWN', 'MARK')
        taken = half == 'corpus' and w[1:3] == ['MARK', 'OK'] and answer == 'accepted'
        if len(w) != 4 or not answer or not (taken or ok(w[1]) and ok(w[2])): print(f'  BAD LINE, not `{form}`: {l}'); bad = 1; continue
        if w[0] in out: print(f'  BAD LINE, listed twice: {w[0]}'); bad = 1
        out[w[0]] = w[1:3] + [answer]
    return out, bad


def corpus(corpus, base, head, changed):
    """A row whose class (cmp.py's kind) differs is red, unless CHANGED lists it: a row both compilers reject, with head's whole
    answer (ID BASE HEAD REASON => ANSWER), or one the base refused for MARKs alone and head accepts (ID MARK OK REASON =>
    accepted): `kind` says MARK of a row with an OWN error too, and that one stays red. No line can list a row the base accepts
    and head refuses."""
    from cmp import OWN, kind, load
    ids = [json.loads(l)['id'] for l in open(corpus)]; B, H = load(base), load(head)
    n = sum(i in B and i in H for i in ids)
    diff = [i for i in ids if kind(B.get(i)) != kind(H.get(i))]
    words = sum(i in B and i in H and i not in set(diff) and B[i] != H[i] for i in ids) if len(diff) < 1000 else '?'
    print(f'  corpus: {n} rows, {len(diff)} verdicts differ ({words} more differ in the message or its place alone)')
    if n != len(ids): print(f'  corpus: {len(ids) - n} rows have no verdict on a side')
    listed, bad = reviewed(changed, 'corpus'); bad |= n != len(ids)
    for i, (old, new, _) in listed.items():
        if i not in ids or [kind(B.get(i)), kind(H.get(i))] != [old, new] or old == new: print(f'  STALE LINE, the row did not change so: {i}'); bad = 1
    for i in diff:
        k = [kind(B.get(i)), kind(H.get(i)), said(H.get(i)).removeprefix('rejected: ')]
        took = listed.get(i) == k and not (k[1] == 'OK' and any(OWN.search(x[1]) for x in B[i]))
        print(f'  {"LISTED" if took else "CHANGED"} {i}: {k[0]} -> {k[1]}\n      base: {said(B.get(i))}\n      head: {said(H.get(i))}')
        if not took: bad = 1
    return 1 if bad else 0


def rows(tree, out):
    """views.py's own list of its programs, whole."""
    sys.dont_write_bytecode = True
    os.makedirs(out, exist_ok=True)
    os.environ['RIG_VIEWS_DIR'] = out + '/work'
    sys.path.insert(0, tree + '/test/views')
    import views as v
    shutil.copyfile(v.prepare()[0], out + '/programs')
    return 0


def programs(top, arm):
    """id: (its shard of 256, its family, its text)."""
    out = {}
    for l in open(f'{top}/{arm}/programs'):
        key, _, js = l.partition('\t'); r = json.loads(js)
        out[r['id']] = (zlib.crc32(key.encode()) % 256 + 1, r['fam'], r['src'])
    return out


def new_in(B, H):
    """The programs of head that the base's tree generates under no name."""
    texts = {s for _, _, s in B.values()}
    return [i for i in H if i not in B and H[i][2] not in texts]


def plan(top, gone, *shards):
    B, H = programs(top, 'base'), programs(top, 'head'); bad = 0
    new = new_in(B, H); renamed = [i for i in H if i not in B and i not in set(new)]
    lost = {i: 'head has no such program' for i in B if i not in H}
    lost.update({i: 'its text is another in head' for i in B if i in H and B[i][2] != H[i][2]})
    listed = {}
    for l in open(gone):
        w = l.split(None, 1)
        if not w or w[0].startswith('#'): continue
        if len(w) != 2: print(f'  BAD LINE, no reason: {w[0]}'); bad = 1
        if w[0] in listed: print(f'  BAD LINE, listed twice: {w[0]}'); bad = 1
        listed[w[0]] = w[-1].strip()
        if w[0] not in lost: print(f'  STALE LINE, the program is in head as it was, or never was in the base: {w[0]}'); bad = 1
    red = [i for i in lost if i not in listed]
    print(f'  programs: base {len(B)}, head {len(H)}; {len(H) - len(new)} held base against head, {len(new)} new, held off against on; '
          f'{len(lost)} of the base gone, {len(lost) - len(red)} of them listed')
    for i in new: print(f'  NEW {i}')
    for i in renamed: print(f'  RENAMED {i}: the base has its text under another name; held base against head')
    for i in lost: print(f'  GONE {i}: {lost[i]}' + (f'; listed: {listed[i]}' if i in listed else '; NOT LISTED'))
    with open(f'{top}/on.shards', 'w') as f:
        f.writelines(f'{k}\n' for k in sorted({H[i][0] for i in new} & set(map(int, shards))))
    return 1 if bad or red or not B or not H else 0


def views(top, changed, *shards):
    """A program held base against head whose findings differ is red, unless both compilers reject it and CHANGED lists it, with
    all of head's findings: views ID BASE HEAD REASON => ANSWER, BASE and HEAD being their classes. A shard's `run` names every
    program its compiler accepts. A new program, and a family, can't be listed."""
    B, H = programs(top, 'base'), programs(top, 'head'); shards = set(map(int, shards)); bad = 0
    new = set(new_in(B, H)); newfams = {H[i][1] for i in new}
    oldfams = {f for _, f, _ in B.values()} | {H[i][1] for i in H if i not in new}
    F, seen, took = {}, {}, {}
    todo = {i for i, (k, _, _) in H.items() if k in shards}
    want = {'base': (shards, todo), 'head': (shards, todo), 'on': ({H[i][0] for i in todo & new}, todo & new)}
    for a, (ks, ids) in want.items():
        F[a] = collections.defaultdict(dict); seen[a] = set(); took[a] = set(); n = 0
        for k in ks:
            f = f'{top}/{a}/out/full/0256-{k:04d}.json.gz'
            if not os.path.exists(f): print(f'  views-full {a}: no shard {k}'); continue
            x = json.load(gzip.open(f, 'rt')); n += 1; seen[a] |= set(x['domain']['oracle']); took[a] |= set(x['domain']['run'])
            for c, i, t in x['details']: F[a][i.split(' ')[0]][c, i] = t
        print(f'  views-full {a}: {n} of {len(ks)} shards, {len(seen[a])} programs, {sum(map(len, F[a].values()))} findings')
        miss = sorted(ids - seen[a])
        if miss: print(f'  views-full {a}: {len(miss)} programs were not checked: {" ".join(miss[:5])}')
        bad |= n != len(ks) or bool(miss) or (a != 'on' and not ids)
    # A finding names a program, or a family. One that names neither is held base against head.
    young = lambda i: i in new or i in newfams
    old = lambda i: i not in new and (i in oldfams or i not in newfams)
    diff = [('base', 'head', i) for i in sorted(set(F['base']) | set(F['head'])) if old(i) and set(F['base'].get(i, ())) != set(F['head'].get(i, ()))]
    diff += [('on', 'head', i) for i in sorted(set(F['on']) | set(F['head'])) if young(i) and set(F['on'].get(i, ())) != set(F['head'].get(i, ()))]
    print(f'  views-full: the findings of {len(diff)} programs or families differ')
    classes = lambda x, i: ','.join(sorted({c for c, _ in F[x].get(i, ())})) or '-'
    answer = lambda x, i: '; '.join(f'{c} {k[len(i):].strip()} {t}'.replace('  ', ' ') for (c, k), t in sorted(F[x].get(i, {}).items())) or 'no finding: as wanted'
    listed, wrong = reviewed(changed, 'views'); bad |= wrong
    for i, (was, now, _) in listed.items():
        if i in H and H[i][0] not in shards: continue
        if i not in H or i in new or [classes('base', i), classes('head', i)] != [was, now] or was == now: print(f'  STALE LINE, the program did not change so: {i}'); bad = 1
    for a, b, i in diff:
        took_by = [x for x in (a, b) if i in took[x]]
        ok = a == 'base' and i in todo and not took_by and listed.get(i) == [classes(a, i), classes(b, i), answer(b, i).strip()]
        print(f'  {"LISTED" if ok else "CHANGED"} {i}' + (' (new: head with the projection on, then off)' if a == 'on' else '') + (f' (accepted by {" and ".join(took_by)})' if took_by else ''))
        for x in (a, b): print(f'      {x}: {answer(x, i)}')
        if not ok: bad = 1
    return 1 if bad else 0


if __name__ == '__main__': sys.exit({'corpus': corpus, 'rows': rows, 'plan': plan, 'views': views}[sys.argv[1]](*sys.argv[2:]))
