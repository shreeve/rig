# tools/burst-core, whole, over a small suite: a shard of the generated
# ownership tests that dies on the first pass is rerun, under its area's
# name, and the gate is GREEN when it passes then; one that dies twice
# leaves the gate red. The shards (`check-views.K`) start before the
# scripts. The real runner, tools/gate-flaky, and tools/gate-stall run; git, Ripsaw, zig,
# nexus, bin/rig, and test/views/views.py are stand-ins, and HOME is a
# folder of the test's own.
source "$ROOT/test/cli/_lib.sh"
no_release

H=$PWD/home; bin=$H/.local/bin; F=$PWD/fixture
mkdir -p "$bin" "$H/.bun/bin" "$H/src/nexus/bin" "$H/cpuq/worktrees" "$F/rig/"{test/rig,test/cli,docs,examples,bin,tools} "$F/trig/tools"
stub() { cat >"$1"; chmod +x "$1"; }
for t in bun rip swarm; do
  real=$(command -v $t) || fail "no $t"
  printf '#!/bin/bash\nPATH="%s:$PATH" exec "%s" "$@"\n' "$bin" "$real" | stub "$bin/$t"
done
command -v nproc >/dev/null || printf '#!/bin/sh\necho 2\n' | stub "$bin/nproc"
printf '#!/bin/sh\nexit 0\n' | stub "$H/src/nexus/bin/nexus"
stub "$bin/zig" <<'EOF2'
#!/bin/bash
for a; do [[ $a == -Dready=* ]] && touch "${a#-Dready=}"; done
exit 0
EOF2
stub "$bin/ripsaw" <<'EOF2'
#!/bin/bash
[[ $1 == run ]] || { echo '{"jobs":[],"host":{"cpus":2,"busy":0}}'; exit 0; }
while [[ $1 != -- ]]; do shift; done; shift
exec "$@"
EOF2
# `git clone` copies the fixture; a revision is always there.
stub "$bin/git" <<EOF2
#!/bin/bash
[[ " \$* " == *" clone "* ]] && { to=\${!#}; cp -R "$F/\$(basename "\$to")" "\$to"; exit; }
[[ " \$* " == *" --git-common-dir "* ]] && { mkdir -p .git; echo .git; exit 0; }
[[ " \$* " == *" rev-parse "* ]] && echo 0123456789
exit 0
EOF2
# Shard 1 dies the first \$DIES times it runs.
stub "$bin/python3" <<EOF2
#!/bin/bash
[[ \$1 == */views.py ]] || exec "$(command -v python3)" "\$@"
[[ " \$* " == *" --shard 1/"* ]] || exit 0
echo views >>"$PWD/ran"
(( \$(grep -c views "$PWD/ran") > DIES )) || { echo "+ dangling made-up"; exit 1; }
EOF2
cp "$ROOT/test/rig.rip" "$F/rig/test/"
cp "$ROOT"/tools/gate-{flaky,stall} "$F/rig/tools/"
printf '#!/bin/sh\nexec "$@"\n' | stub "$F/rig/tools/no-swap"
printf '#!/bin/sh\nexit 0\n' | stub "$F/rig/bin/rig"
cp "$F/rig/bin/rig" "$F/rig/bin/rig-oracle"
printf 'echo small >>"%s"\n' "$PWD/ran" >"$F/rig/test/cli/small.sh"
: >"$F/rig/test/rig/none.rig.test"
echo 0123456789 >"$F/trig/tools/rig-pin"

gate() { rm -f ran; HOME=$H DIES=$1 RIG_SUITE_W=1 RIG_GATE_CACHE= RIG_GATE_BUILT=${BUILT:-} RIPSAW_ACTIVE= bash -s 0123456789012345678901234567890123456789 views cli.small <"$ROOT/tools/burst-core" 2>&1; }

out=$(gate 0); expect_rc $? 0 "a gate whose shards pass: $out"
expect_has "$out" "burst-core: GREEN" "a gate whose shards pass"
expect_eq "$(tr '\n' ' ' <ran)" "views small " "the shard starts before the script"
expect_eq "$(cat "$H"/gate-logs/runs/*/done | tr '\n' ' ')" "check-views.1 check-views.2 cli.small " "the first pass's record"

out=$(gate 1); expect_rc $? 0 "a shard that dies once: $out"
expect_has "$out" "check-views.1: test/views/views.py" "the first death is shown"
expect_has "$out" "rerunning (8 workers): views" "the dead shard's area is rerun"
expect_has "$out" "burst-core: GREEN" "a shard that passes on rerun"
expect_eq "$(tr '\n' ' ' <ran)" "views small views " "only the area of the dead shard ran again"

out=$(gate 2); expect_rc $? 1 "a shard that dies twice: $out"
expect_has "$out" "died twice, or not rerun:" "the gate says so"
expect_has "$out" "check-views.1" "the shard is named"
grep -q "burst-core: GREEN" <<<"$out" && fail "a gate with a dead shard was GREEN: $out"

# A release's RIG_GATE_BUILT looks at the rigs that were tested, and the gate is red when it says no.
printf '#!/bin/bash\necho "$1" >>"%s"\n[ ! -e "%s" ]\n' "$PWD/looked" "$PWD/other-rig" | stub "$PWD/look"
out=$(BUILT="bash $PWD/look" gate 0); expect_rc $? 0 "a release's gate: $out"
expect_eq "$(grep -c '/rig/bin$' looked)" 1 "the rigs are looked at once"
touch other-rig; out=$(BUILT="bash $PWD/look" gate 0); expect_rc $? 1 "a release's gate on another rig: $out"
exit 0
