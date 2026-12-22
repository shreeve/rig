# std_file_ops.sh's checks of FIFOs, and of a stdin inherited not
# blocking, in --release (that script says what they are).
# timeout: 300
# builds: shared
source "$ROOT/test/cli/_std_file_ops_lib.sh"

run_fifos release
exit 0
