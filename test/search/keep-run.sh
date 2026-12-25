#!/bin/bash
# keep-run.sh OUT DIR BUILD...: genkeep.py's forms, then LOTS (10) random lots of 200, judged by each BUILD in DIR (a folder each, with bin/rig and std).
# With a fault of keepfault.py in it, each must show MISSED or UNSAFE among the forms; a compiler without one shows neither. NOREF=: with its reference.
# The results are written into OUT.
here=$(cd "$(dirname "$0")" && pwd); out=${1:?OUT DIR BUILD...} D=$(cd "${2:?DIR}" && pwd) || exit 1; shift 2; mkdir -p "$out" && cd "$out" || exit 1
for f in "$@"; do n=$(basename "$f")
  NOREF=${NOREF-1} W=${W:-8} GENARG=forms LOTS=1 python3 "$here/pack.py" "$D/$f" 400 "f-$n" 1 genkeep.py >/dev/null 2>&1
  [ "${LOTS:-10}" = 0 ] || NOREF=${NOREF-1} W=${W:-8} LOTS=${LOTS:-10} python3 "$here/pack.py" "$D/$f" 200 "r-$n" 1 genkeep.py >/dev/null 2>&1
  echo "== $f"; for t in f r; do [ "$t$LOTS" = r0 ] || echo "$t: $(grep -E "MISSED|REFUSED|UNSAFE|verdict|stopped|ALONE" "pack-$t-$n.sum" | tr '\n' ' ')"; done
  grep -v "refused 0; .*accepted 0$" "pack-f-$n.forms" | sed 's/^/   /' | cut -c1-160
done
