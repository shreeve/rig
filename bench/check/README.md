# Check-speed guard

`guard.py` holds `rig check` to what it has won: the instructions it retires on a generated workload, each pass's time, and how the cost grows with a program's size, against `guard.txt` (macOS only; `--update` writes a new baseline).
The pass times count only on a quiet machine: by hand they are skipped above a load of 5, and with `--wait MINUTES`, as a release runs it, the guard waits for one, and fails without.
`gen.py` writes the programs: one generator for each dimension (functions, statements, fields, variants, methods, modules), and a `workload` of all of them in one program about the size of Trig's parser.
`guard.txt` holds the baseline: the workload's instruction count and each pass's time. Its head says which compiler, which machine, and how it was taken.
A new baseline closes no regression: the one before it, and what `rig check` has lost since 0.4.0, are in [the record](../../docs/history/records/2026-12/check-guard-dude/README.md).
