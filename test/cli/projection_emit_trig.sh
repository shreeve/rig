# projection_emit.sh's comparison (that script says what it is) of Trig's
# release program (TRIG, default ~/Data/Code/trig), which is required.
# timeout: 900
# memory: 8G
# memory-need: 5G
# cpus: 4
# disk: 512M
source "$ROOT/test/cli/_projection_emit_lib.sh"

trig=${TRIG:-$HOME/Data/Code/trig}
# Trig is a required root: a run with no Trig checkout fails, as any
# comparison that does not run (burst's tools/burst-core clones one).
[[ -d $trig/src && -f $trig/tools/trig/main.rig ]] || fail $? "no Trig checkout at $trig (TRIG): Trig's packages and frames are not compared"
compare_emit --trig "$trig"
