# Cutting a release

Only the owner approves a release. A release is a merge of a tested
commit to `main`, an annotated tag on it, a GitHub release with its
notes, and Trig moved onto it. Every change ships in the current line
(`v0.7.x` today); an earlier line gets no more releases.

## 1. The release commit

On a branch (`wt new release-X.Y.Z`), one commit, `release: vX.Y.Z`,
that changes:

- **`build.zig`:** the version.
- **`README.md`:** the version it names.
- **`CHANGELOG.md`:** "## Unreleased (X.Y.Z)" becomes "## X.Y.Z
  (DATE)". Every form the last release accepted that this one rejects
  is listed, with its migration script.
- **`docs/releases/vX.Y.Z.md`:** the notes, one page: what the release
  brings, what it rejects that the last accepted, how to upgrade, and
  what follows. Its links are relative; step 4 makes them absolute.
- **`HANDOFF.md`:** the state, with the new tag.

Its body says where the notes are and whether any safe program needs a
change.

## 2. The gates, on that commit

The gates of a release ([gates.md](gates.md)), every one on the
release commit itself:

- `all` on burst (`ssh burst bash -s FULL_SHA all < tools/burst-core`)
  and on the Mac (`swarm test/rig.rip all -q -w 4`, with Ripsaw's
  launcher);
- Trig's unit gate and release-check;
- Trig's full gate, and **Trig's sign-off** before the tag;
- loco's light gate and the bench guards;
- for a change to the view rules, the projection gates.

## 3. Merge and tag

```sh
gh pr merge N --merge --match-head-commit RELEASE_SHA
git fetch -q; M=$(git rev-parse origin/main)
test "$(git rev-parse $M^{tree})" = "$(git rev-parse RELEASE_SHA^{tree})"   # main's tree is the tested tree
test -z "$(git ls-remote --tags origin vX.Y.Z)"                             # the tag is new
git show $M:build.zig | grep -qF 'const version = "X.Y.Z";'                  # the binary says X.Y.Z
git show $M:README.md | grep -qF '`vX.Y.Z` ([its summary]'                  # README names it
git tag -a vX.Y.Z "$M" -m "Rig X.Y.Z"
git push origin refs/tags/vX.Y.Z
```

Always `--merge` (a merge commit), never a squash or a rebase, so the
tested commits are the ones on main.

v0.7.4 was first tagged with `build.zig` still at 0.7.3, and its tag
was moved to the fix (#1518) the same night; the two version checks
above stop that.

## 4. The GitHub release

The notes, less their `# Rig X.Y.Z` title, with every relative `.md`
link rewritten to `https://github.com/shreeve/rig/blob/vX.Y.Z/PATH`
(checking each file exists), become the release body:

```sh
gh release create vX.Y.Z --verify-tag --title "Rig X.Y.Z" --notes-file NOTES
```

Then read the body back (`gh release view vX.Y.Z --json body`) and
check each link's file exists at the tag (`git cat-file -e vX.Y.Z:PATH`).
The script that did this for 0.7.3 is
[records/2026-12/projection/release-tag.sh](../../history/records/2026-12/projection/release-tag.sh);
change its version and commits before use.

## 5. Trig onto the release

- **Warn first, for a breaking release.** Before merging anything that
  rejects a form the last release accepted, send Trig one line naming
  what breaks and the migration script, and wait for its answer.
- **The pin.** After the tag, a Trig PR changes only `tools/rig-pin`
  to the release commit, with Trig's full gates and a confirming
  timing of the old pin against the new one (two builds a side). Trig's
  lead merges it on pass. Trig's builds print the Rig commit they use.
- pup's default Rig moves to the release (`/zfs/trig-pup/rig-<sha>`).

## 6. Cleanup

- Delete the release branch on GitHub and its worktree (`wt done
  release-X.Y.Z`), and every branch that merged.
- `main` is the only branch; `git ls-remote --heads origin` shows only
  it, and `git worktree list` only the main checkout.
- Tell the owner: one text, `send-imessage "Rig: vX.Y.Z released
  (...). No action needed."` ([rules.md](rules.md)).
