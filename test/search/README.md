# Searches for wrong verdicts

Generators of programs that move, store, view and keep values, and the judges that hold a compiler to what
[CORE](../../docs/CORE.md) says of each. Every program says what it wants (`# want: accept` or `reject`), written from CORE and
not from what a compiler does. The suite doesn't run them: they are for by hand, after a change of the ownership rules.
A search that finds nothing is a sample, and no proof.

`REL` is a folder with `bin/rig`, `bin/rig-oracle` and `std`, such as a checkout after `zig build` and `zig build oracle`.
`NC` is the same with the fault `no-conflicts` (below). `W` is the number of jobs at once, `PACKTMP` where the temporary
folder goes. Give each run a memory limit. The times are with 8 jobs on a shared x86-64 machine, the last row's with 24 and 12.

| Generator | What it makes | Command, programs, time |
|---|---|---|
| `gensame.py` | an operation's source and target are the same storage, or overlap | `python3 judgesame.py REL OUT`: 7,485, 2 min |
| `gensame2.py` | the same in generic bodies, actors, and Tables | `GEN=gensame2.py python3 judgesame.py REL OUT`: 8,577, 3 min |
| `genkeep.py`, its forms | generics, closures, tasks, actors, and channels keep views: a pair for each form | `GENARG=forms LOTS=1 python3 pack.py REL 400 f 1 genkeep.py`: 200, 15 s |
| `genkeep.py`, by chance | the same, mixed | `python3 pack.py REL SECONDS r SEED genkeep.py`: about 75 a second |
| `genread.py` | a part read through a view that a place holds, while the place may change | `python3 judgeread.py REL NC OUT 1`: 6,333, 3 min |
| `genkloop.py` | walks of a counted List, a second task beside a loop, two element types | `LOTS=21 python3 pack.py REL 600 kloop 1 genkloop.py`: 35 s |

`judgesame.py` and `judgeread.py` write `OUT`, `OUT.sum`, and `OUT.kept/`. `pack.py` writes `pack-TAG.sum`, `pack-TAG.forms`
and `found-TAG/` into the folder it is started from, so start it outside the checkout.

## What a sound compiler shows

- `judgesame.py`: "against CORE" names only programs that want `accept`, never one that wants `reject`; every accepted program is `clean`.
- `pack.py`: no `MISSED` and no `UNSAFE`. Among the forms of `genkeep.py` it shows one `ACCEPTED ALONE`, `x_gen_local_escapes`: its `main` is
  accepted, and its generic body is refused, as it should be.
- `judgeread.py`: no program that wants `reject` is accepted; the accepted ones are clean.

Known, and safe, since they refuse too much:

- 0.7.14 refuses 168 programs of `gensame2.py` that want `accept`, 164 of them an element stored by `xs[0] = <x` in a generic body
  ("copies a `T`").
- Of `genkloop.py`'s programs, 0.7.14 refuses three that want `accept` (`CONTROL REFUSED`, all `two_pick_ls`). The reference refuses 320 that
  the compiler accepts: in a walk of a List behind a shared handle, `for q in h` or `?h`, it takes `w = ?q` for a view of the name `q`, where SPEC
  has it view the element ([ROADMAP](../../docs/ROADMAP.md)). It is undecided on 96 more. These 416 are the `ACCEPTED ALONE`.

## What a faulty one shows

A judge that has never reported a fault proves little, so `keepfault.py` puts one into a clone of the source:

```bash
python3 keepfault.py list             # the faults, and the forms each lets through
python3 keepfault.py test ROOT        # each number must be 1: the fault still finds its place in the source at ROOT
python3 keepfault.py ROOT FAULT       # then build ROOT
bash keep-run.sh OUT DIR FAULT...     # genkeep.py's forms and 2,000 more by chance, on each build DIR/FAULT
```

Of the 100 forms that want `reject`, a compiler with the fault accepts:

| Fault | Accepted |
|---|---:|
| `result-views-nothing` | 42 |
| `task-keeps-nothing` | 18 |
| `call-stores-nothing` | 17 |
| `closure-views-nothing` | 14 |
| `actor-task-keeps-nothing` | 3 |
| `closure-store-forgotten` | 1 |
| `channel-of-views`, `generic-homes-unasked` | 0: another rule refuses the same programs. The `fail` cases of `test/rig` see these two |

- 0.7.13 accepts 45 programs of `gensame.py` that want `reject`; its hole was `name = <name` (0.7.14's notes).
- `genflip.py` tries the judge itself: it exchanges what one pair wants. `GENARG= LOTS=1 python3 pack.py REL 90 flip 900001 genflip.py`
  must report one `MISSED` and one `CONTROL REFUSED`.
- No fault has been tried on `gensame2.py`. Instead, each of its refusals in a rewritten program counts only on the named line, with the named
  words, and beside a twin that is accepted.

The smallest programs are normal tests: `test/rig/ownership-same-storage.rig.test`.
