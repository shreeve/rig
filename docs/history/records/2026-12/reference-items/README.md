# The reference checker, where an associated type is a write view (2026-12-24)

Rig's ownership checker is tested against a second one, the reference checker
(`bin/rig-oracle`). On generic bodies whose associated type is a write view at
some instances only (`type Item` as `!X` or `(!X)?`), the second one mostly
gives no answer. 0.7.12 shipped so. The [ROADMAP](../../../../ROADMAP.md#moved-to-later-and-tracked)
tracks it as a debt.

The programs: a generic body starts a task that is given an `M.Item`, holds the
task in one of 38 ways, and gives it away in one of 12. `main` then reads the
value that the task writes to. All 1,780 must be refused.

| The reference checker of 0.7.12 | Programs |
|---|---:|
| refuses, for another mistake: a `defer` that moves the item. It refuses the 24 harmless twins too | 24 |
| undecided: the instance, written out at its types, does not pass the type check | 1,420 |
| does not judge: the module has type errors of its own | 336 |

0.7.12's compiler refuses all 1,780, 1,344 of them by its new rule: those are what 0.7.10 and
0.7.11 accept. All 1,344 are among the 1,420, so on them the reference gives no answer at all.
The other 436 test nothing of the rule: 0.7.11 refused them already, for other mistakes.

The debt is paid when the reference refuses all it can judge: today
24 + 1,420 = 1,444.

## Count again

`klass.py` must lie beside `lossi.py`, which reads the programs' first lines from
it. Each script writes into the folder it runs in, so run copies, from the root of the
repository, with `W` an empty folder:

```sh
zig build oracle
R=$PWD; cp docs/history/records/2026-12/reference-items/*.py "$W"; cd "$W"
python3 lossi.py                              # lossi.json, 3,560 programs
python3 orun.py "$R/bin/rig-oracle" out lossi   # about three minutes
```

The last lines count the programs by what they are (`no` must be refused; `ctl` is the same
program with a harmless item), then the reference's verdict, then the compiler's. The 1,780 are
those marked `no`. `none` is a program that is not judged; the last column says `accept` there,
because the ownership check did not run: `rig check` refuses it for its types.
