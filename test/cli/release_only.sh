# A script marked `# release-only: GLOB...` (docs/internals/process/gates.md,
# "Release-only scripts") is left out only under RIG_GATE_RELEASE_ONLY=1,
# and then only when the change (the working tree against its merge base
# with origin/main) touches none of its inputs: the globs, the script and
# the files named for it, a path its code names under $ROOT, or the runner.
# Without the flag, with RIG_GATE_FULL=1, named, or with nothing changed
# (a release gate on main), it runs. The repository here is a stand-in,
# with a stand-in zig, so no build is needed.
source "$ROOT/test/cli/_lib.sh"

mkdir -p r/test/rig r/test/cli r/docs r/examples r/fake r/bin r/tools r/src
cp "$ROOT/test/rig.rip" r/test/
printf '#!/bin/sh\nexit 0\n' >r/fake/zig
printf '#!/bin/sh\nexit 0\n' >r/bin/rig
printf '#!/bin/sh\nexit 0\n' >r/bin/rig-oracle
printf '#!/bin/sh\nexec "$@"\n' >r/tools/no-swap
printf '#!/bin/sh\nexit 0\n' >r/tools/helper
chmod +x r/fake/zig r/bin/rig r/bin/rig-oracle r/tools/no-swap r/tools/helper
printf '# release-only: src/pgo.zig\n"$ROOT/tools/helper"\nexit 0\n' >r/test/cli/rel.sh
printf 'exit 0\n' >r/test/cli/always.sh
printf 'pgo\n' >r/src/pgo.zig
printf 'sema\n' >r/src/sema.zig
printf '# Doc\n' >r/docs/D.md
printf '.swarm/\n.zig-cache/\nbin/\nfake/\n' >r/.gitignore
git -C r init -q && git -C r add -A && git -C r -c user.name=t -c user.email=t@t commit -qm base || fail $? "the stand-in repository"
git -C r update-ref refs/remotes/origin/main HEAD
run() { (cd r && PATH="$PWD/fake:$PATH" RIPSAW_ACTIVE= RIG_UNIT_LAUNCHER= RIG_BUILD_STORE= "$@" swarm test/rig.rip cli -q 2>&1); }
skips() { grep -q "release-only script.* not run.*cli.rel" <<<"$1"; }

out=$(run env RIG_GATE_RELEASE_ONLY=1); expect_rc $? 0 "nothing changed: $out"
skips "$out" && fail "a release gate (nothing changed against origin/main) left cli.rel out: $out"

printf 'more\n' >>r/docs/D.md
out=$(run env RIG_GATE_RELEASE_ONLY=1); expect_rc $? 0 "a doc changed: $out"
skips "$out" || fail "a doc's change ran cli.rel: $out"
grep -q "cli.always" <<<"$(grep 'not run' <<<"$out")" && fail "an unmarked script was left out: $out"
out=$(run env RIG_GATE_RELEASE_ONLY=1 RIG_GATE_FULL=1); expect_rc $? 0 "RIG_GATE_FULL=1: $out"
skips "$out" && fail "RIG_GATE_FULL=1 left cli.rel out: $out"
out=$(run env); expect_rc $? 0 "without the flag: $out"
skips "$out" && fail "a run without RIG_GATE_RELEASE_ONLY=1 left cli.rel out: $out"
out=$(cd r && PATH="$PWD/fake:$PATH" RIPSAW_ACTIVE= RIG_UNIT_LAUNCHER= RIG_BUILD_STORE= RIG_GATE_RELEASE_ONLY=1 swarm test/rig.rip cli.rel -q 2>&1); expect_rc $? 0 "named: $out"
skips "$out" && fail "naming cli.rel left it out: $out"

for input in src/pgo.zig tools/helper test/cli/rel.sh test/rig.rip; do
    git -C r checkout -q -- .
    printf '\n' >>"r/$input"
    out=$(run env RIG_GATE_RELEASE_ONLY=1); expect_rc $? 0 "$input changed: $out"
    skips "$out" && fail "a change to $input, an input of cli.rel, left it out: $out"
done
git -C r checkout -q -- .
printf '\n' >>r/src/sema.zig
out=$(run env RIG_GATE_RELEASE_ONLY=1); expect_rc $? 0 "src/sema.zig changed: $out"
skips "$out" || fail "a change to src/sema.zig, not an input of cli.rel, ran it: $out"
exit 0
