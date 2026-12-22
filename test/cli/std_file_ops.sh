# std.file's layer of operations: append, rename, mkdir, remove, unlink,
# rmdir, exists,
# open and create giving a File read and written as a net.Stream is,
# an open of a FIFO that does not wait for its writer (`wait: false`),
# missing parents made only with `parents: true`, each failure a
# file.Error; and every call a fallible waiting point, failing in a
# task past its deadline or canceled. In debug (sanitized) and --release. The debug half
# (sanitized); std_file_ops_release.sh is the --release half.
# timeout: 300
# builds: shared
source "$ROOT/test/cli/_std_file_ops_lib.sh"

run_mode debug
exit 0
