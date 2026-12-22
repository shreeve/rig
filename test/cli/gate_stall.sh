# tools/gate-stall saves one whole `ripsaw status --json` for each stall:
# rig's runs waiting past its limit while under half the CPUs are busy. A
# busy host, or another project's waiting runs, is no stall, and a status
# it cannot read ends nothing. A stand-in `ripsaw` prints what `now` holds.
source "$ROOT/test/cli/_lib.sh"

mkdir -p fake
printf '#!/bin/sh\ncat "%s/now"\n' "$PWD" >fake/ripsaw
chmod +x fake/ripsaw
status() { printf '{"host":{"cpus":96,"busy":%s},"memory_turn":{"run":7},"jobs":[{"label":"%s","waiting":%s,"held":"memory"}]}' "$1" "$2" "$3" >now.new; mv now.new now; }
# watch DIR: how many files are saved in DIR over about two seconds of `now`.
watch() {
  sleep 2 & local pid=$!
  PATH="$PWD/fake:$PATH" python3 -I "$ROOT/tools/gate-stall" "$1" "$pid" --every 0.1 --after 0.5 || fail $? "gate-stall failed"
  ls "$1" 2>/dev/null | wc -l | tr -d ' '
}

status 5 rig:unit 396
expect_eq "$(watch idle)" 1 "one file for a stall that goes on"
expect_eq "$(cat idle/stall-*.json)" "$(cat now)" "the status, whole"
status 90 rig:unit 396
expect_eq "$(watch busy)" 0 "a busy host"
status 5 emdb:rel 3
expect_eq "$(watch other)" 0 "another project's waiting run"
status 5 rig:unit 0
expect_eq "$(watch none)" 0 "nothing waits"
echo 'no pool' >now
expect_eq "$(watch bad)" 0 "a status that is not JSON"

# Only the build waits, behind other checkouts' builds: no stall, and the
# report says so with the pool's reason. With cases waiting too it is one.
job() { printf '{"label":"%s","waiting":%s,"held":"%s","dir":"%s"}' "$1" "$2" "$3" "$4"; }
jobs() { local IFS=,; printf '{"host":{"cpus":96,"busy":5},"jobs":[%s]}' "$*" >now.new; mv now.new now; }
report() { python3 -I "$ROOT/tools/gate-stall" --report "$1"; }
jobs "$(job rig:build 1 "label limit" "$PWD")" "$(job rig:unit 9 memory /elsewhere)"
expect_eq "$(watch build)" 1 "one file while the build waits"
expect_eq "$(report build)" "waiting for the build: label limit; the pool's status then is in $(ls build/build-wait-*.json)" "the build's wait"
jobs "$(job rig:build 1 "label limit" "$PWD")" "$(job rig:unit 9 "memory turn" "$PWD")"
expect_eq "$(watch cases)" 1 "one file while cases wait"
expect_eq "$(report cases)" "STALL: 9 cases waited over a minute on an idle host, held by: memory turn; the pool's status then is in $(ls cases/stall-*.json)" "the cases' wait"
jobs "$(job rig:unit 9 memory /elsewhere)"
expect_eq "$(watch elsewhere)" 0 "another checkout's cases"
exit 0
