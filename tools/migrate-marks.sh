#!/bin/sh
# tools/migrate-marks.sh [--apply] [-j N] [--rig PATH] PATH...: write the `?`
# 0.7.5 asks for where a name a header binds with no `?` is kept (CORE §2,
# "When a header reads something you own or can write with no `?`"): each
# fix `rig check --fixes=json` offers for `view.kept` and `view.returned`,
# made by tools/migrate-0.7.py's fix loop, and no other. Without --apply it
# prints the diff. The marked program emits the same Zig.
exec python3 "$(dirname "$0")/migrate-0.7.py" --once-steps=off --only=view.kept,view.returned "$@"
