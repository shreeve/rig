# tools/gate-select, the selection of docs/internals/process/gates.md
# ("Selection"): a change to docs alone runs the docs' examples, the
# oracle's docs and lint, and the scripts that read the docs (sigil_table
# reads every tracked .md, hints_count the docs' reject blocks); a change
# to the compiler's shared passes, std, the runner, or a path no rule
# knows selects every job; a test file selects its own area; and shadow
# mode reports a death outside the selection as MISSED and decides
# nothing. No build is needed: the run it reads is a fixture.
source "$ROOT/test/cli/_lib.sh"

G=$ROOT/tools/gate-select
[ -x "$G" ] || fail $? "no tools/gate-select"
cd "$ROOT" || fail $? "cd ROOT"

fast=$("$G" fast docs/SPEC.md README.md) || fail $? "docs alone have no fast path"
for want in doc oracle.docs oracle.lint cli.sigil_table cli.hints_count; do
    grep -qx -- "$want" <<<"$fast" || fail "docs alone do not run $want: $fast"
done
grep -qx 'cli.projection_emit' <<<"$fast" && fail "docs alone run cli.projection_emit, which reads no doc"
"$G" fast docs/SPEC.md src/sema.zig >/dev/null && fail "a compiler change took the docs' fast path"
"$G" fast std/README.md >/dev/null && fail "std's Markdown took the docs' fast path"
"$G" fast >/dev/null && fail "no change took the docs' fast path"

for path in src/sema.zig std/text.rig test/rig.rip build.zig no/such/path; do
    expect_eq "$("$G" plan "$path" | tail -1)" "selection: everything" "$path selects every job"
done
plan=$("$G" plan test/rig/types-cell.rig.test | tail -1)
expect_has "$plan" "area:types-cell" "a test file selects its own area"
expect_has "$plan" "pack:types" "a test file selects its family's packs"
expect_has "$plan" "id:oracle.tests" "a test file selects the oracle's tests"
expect_has "$("$G" plan test/cli/gate_select.sh | tail -1)" "id:cli.gate_select" "a script selects its own job"

# Shadow mode: a fixture run in which a death inside the selection and one
# outside it are both seen, and only the outside one is MISSED.
cd "$OLDPWD" || fail $? "cd back"
mkdir -p run/done run/died
printf '{"verb":"fail","file":"types-cell.rig.test"}' >run/done/types-cell.000
printf '{"verb":"test","file":"types-cell.rig.test"}' >run/died/types-cell.001
printf '{"verb":"script","file":"test/cli/lsp.sh"}' >run/died/cli.lsp
printf '{"verb":"fail","file":"ownership-cell.rig.test"}' >run/done/ownership-cell.000
out=$(cd "$ROOT" && "$G" shadow "$OLDPWD/run" test/rig/types-cell.rig.test) || fail $? "shadow mode decided: $out"
expect_has "$out" "would run 2 of 4 jobs" "the count of jobs selected"
expect_has "$out" "MISSED cli.lsp" "a death outside the selection"
grep -q "MISSED types-cell" <<<"$out" && fail "a death inside the selection was MISSED: $out"
out=$(cd "$ROOT" && "$G" shadow "$OLDPWD/run" src/sema.zig) || fail $? "shadow mode on a compiler change"
expect_has "$out" "every job" "a compiler change selects every job"

# The sample of the generated ownership tests, by the ids it has had
# (`views.K`, then `check-views.K`); `views-full.K` is not in the core.
mkdir -p views/done views/died
for id in views.1 check-views.2 views-full.3; do printf '{"verb":"views","file":"test/views/views.py"}' >"views/died/$id"; done
out=$(cd "$ROOT" && "$G" shadow "$OLDPWD/views" test/views/known.txt) || fail $? "shadow mode on the generated tests: $out"
expect_has "$out" "would run 2 of 3 jobs" "both names of the sample's shards"

# A library parts of a split script source is no job; its parts are.
got=$(python3 "$ROOT/tools/gate-select" plan test/cli/_pgo_lib.sh) || fail $? "plan of a script library"
expect_has "$got" "id:cli.pgo_strip" "a part that sources the library"
[[ $got != *id:cli._* ]] || fail "a library was selected as a job: $got"
exit 0
