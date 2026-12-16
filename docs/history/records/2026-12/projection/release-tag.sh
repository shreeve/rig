#!/bin/bash
# release-tag.sh: how v0.7.3 was merged, tagged, and published (2026-12-15). Edit the version, the
# release commit R, the expected origin/main, the PR number and the worktree before use.
set -euo pipefail; export GH_REPO=shreeve/rig
cd ~/Data/Code/worktrees/rig/release-0.7.3
R=9ef05fe8cd2c91f3ff11b5e182fca706e8dc4b5c
git fetch -q; [ "$(git rev-parse origin/main)" = 0396af4f57ed0c8151046000852909c1335bbc4f ]; [ "$(git rev-parse HEAD)" = $R ]
gh pr ready 1509 >/dev/null; gh pr merge 1509 --merge --match-head-commit $R; sleep 3; git fetch -q
M=$(git rev-parse origin/main); [ "$(git rev-parse $M^{tree})" = "$(git rev-parse $R^{tree})" ]; echo "main $M, tree = tested release"
test -z "$(git ls-remote --tags origin v0.7.3)"
git tag -a v0.7.3 "$M" -m "Rig 0.7.3"; git push -q origin refs/tags/v0.7.3; git ls-remote --tags origin 'v0.7.3*'
O=$(mktemp -d)/rel073.md
python3 -I - > $O <<'PY'
import re,os
t=open('docs/releases/v0.7.3.md').read()
t=re.sub(r'\A# Rig 0\.7\.3\n\n','',t)
def f(m):
    u=m[1]
    if re.match(r'(https?:|#)',u): return m[0]
    p,_,a=u.partition('#')
    if not p.endswith('.md'): return m[0]
    q=os.path.normpath(os.path.join('docs/releases',p)); assert os.path.exists(q),q
    return '](https://github.com/shreeve/rig/blob/v0.7.3/'+q+('#'+a if a else '')+')'
print(re.sub(r'\]\(([^)\s]+)\)',f,t),end='')
PY
test "$(wc -c < $O)" -gt 1000
gh release create v0.7.3 --verify-tag --title "Rig 0.7.3" --notes-file $O
gh release view v0.7.3 --json tagName,name,isDraft,isPrerelease,url -q .
gh release view v0.7.3 --json body -q .body > $O.live
for u in $(grep -o 'https://github.com/shreeve/rig/blob/v0.7.3/[^)#]*' $O.live | sort -u); do git cat-file -e "v0.7.3:${u#*blob/v0.7.3/}" && echo "ok ${u##*/}"; done
git push -q origin --delete release-0.7.3; cd ~/Data/Code/rig; wt done release-0.7.3 2>&1 | tail -1
echo "
## $(date '+%F %H:%M'): RELEASED v0.7.3 = $M (PR #1509 merged; tree = tested release 9ef05fe8c). GitHub release published with absolute links." >> ~/Data/Code/Claude/rig/rig/round-031-queue.md
