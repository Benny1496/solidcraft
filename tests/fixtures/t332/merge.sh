#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t332-results"
old="$RUNNER_TEMP/t331-results"
test "$(git rev-parse HEAD^{tree})" = 3b6606ded15dd6c85de9000e91e9c02c61b7c86a
candidate=$(head -n1 "$old/candidate.txt")
oldtree=$(cat "$old/new-merge.txt")
test "$(git rev-parse "$candidate^{tree}")" = "$TESTED_TREE"
printf '%s\n' crates/ui-egui/src/drawing_sheet_page.rs crates/ui-egui/src/drawing_workspace.rs crates/ui-egui/src/drawing_workspace/browser.rs crates/ui-egui/src/lib.rs > "$out/expected-four.txt"
git diff --name-only "$candidate" "$oldtree" -- $(cat "$old/merged-pr-files.txt") > "$out/changed-four.txt"
cmp "$out/expected-four.txt" "$out/changed-four.txt"
git diff --full-index "$candidate" "$oldtree" -- $(cat "$out/expected-four.txt") > "$out/t331-four-file-diff.patch"
git fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/tangency-labs/solidcraft.git "$MAIN_NEW"
test "$(git rev-parse FETCH_HEAD)" = "$MAIN_NEW"
git merge-tree --write-tree --merge-base="$BASE" "$MAIN_NEW" "$PR_HEAD" > "$out/new-old-merge.txt"
git merge-tree --write-tree --merge-base="$BASE" "$MAIN_NEW" "$candidate" > "$out/new-merge.txt"
before=$(cat "$out/new-old-merge.txt")
tree=$(cat "$out/new-merge.txt")
git cat-file -e "$before^{tree}"
git cat-file -e "$tree^{tree}"
git diff --check "$MAIN_NEW" "$tree"
git diff --name-only "$before" "$tree" > "$out/merge-delta.txt"
cmp "$old/changed-files.txt" "$out/merge-delta.txt"
git diff --name-only "$MAIN_NEW" "$tree" > "$out/merged-pr-files.txt"
cmp "$old/merged-pr-files.txt" "$out/merged-pr-files.txt"
git diff --full-index "$candidate" "$tree" -- $(cat "$out/expected-four.txt") > "$out/current-four-file-diff.patch"
git diff --stat "$MAIN" "$MAIN_NEW" > "$out/upstream-delta-stat.txt"
git diff --name-only "$MAIN" "$MAIN_NEW" > "$out/upstream-delta-paths.txt"
git diff --binary --full-index "$MAIN_NEW" "$tree" > "$out/merged-pr.patch"
git diff --name-only "$candidate" "$tree" -- $(cat "$out/merged-pr-files.txt") > "$out/current-changed-product.txt"
cmp "$out/expected-four.txt" "$out/current-changed-product.txt"
test "$(git ls-remote https://github.com/Benny1496/solidcraft.git refs/heads/feature/issue-15776-drawings-20261113 | cut -f1)" = "$PR_HEAD"
preview=$(printf '%s\n' 'T332 native integration preview' | git -c user.name='SolidCraft validation' -c user.email='validation@example.invalid' commit-tree "$tree" -p "$MAIN_NEW")
git switch --detach "$preview"
git update-ref refs/remotes/origin/main "$MAIN_NEW"
test "$(git rev-parse HEAD^{tree})" = "$tree"
test "$(git merge-base HEAD refs/remotes/origin/main)" = "$MAIN_NEW"
git show -s --format='%H%n%T%n%P' HEAD | tee "$out/merged-candidate.txt"
git status --porcelain --untracked-files=no > "$out/worktree-before.txt"
test ! -s "$out/worktree-before.txt"
git ls-remote https://github.com/tangency-labs/solidcraft.git refs/heads/main > "$out/main-observed.txt"
printf '%s\n' "$PR_HEAD" "$TESTED_TREE" "$MAIN" "$MAIN_NEW" "$BASE" > "$out/source-pins.txt"
