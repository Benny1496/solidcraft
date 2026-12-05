#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t323-results"
input="$RUNNER_TEMP/t323-input"
src="$RUNNER_TEMP/t323-source"
mkdir -p "$out"
(cd "$input"; sha256sum --strict -c SHA256SUMS)
printf '%s  %s\n' "$PATCH_SHA256" "$input/reviewed-candidate.patch" | sha256sum --strict -c
printf '%s\n' "$TESTED_COMMIT" "$TESTED_TREE" "$MAIN" | cmp - "$input/candidate.txt"
git init "$src"
cd "$src"
git config core.autocrlf false
git config user.name 'SolidCraft validation'
git config user.email 'validation@example.invalid'
git fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/tangency-labs/solidcraft.git "$MAIN" "$LATEST"
git fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/Benny1496/solidcraft.git "$OLD_HEAD"
test "$(git cat-file -t "$OLD_HEAD")" = commit
test "$(git cat-file -t "$LATEST")" = commit
git checkout --detach "$MAIN"
git apply --check --index "$input/reviewed-candidate.patch"
git apply --index "$input/reviewed-candidate.patch"
git diff --cached --check
git diff --cached --name-only > "$out/changed-files.txt"
cmp "$input/changed-files.txt" "$out/changed-files.txt"
test "$(wc -l < "$out/changed-files.txt")" -eq 9
test "$(git write-tree)" = "$TESTED_TREE"
# Retain the old published PR as the first parent, and the tested main as the second.
# This is a new history-preserving commit with the exact tested tree, not a new tested SHA.
candidate=$(git commit-tree "$TESTED_TREE" -p "$OLD_HEAD" -p "$MAIN" -m 'test(drawings): finish W23 assembly sheet checks on integrated main')
git show -s --format='%H%n%T%n%P' "$candidate" > "$out/publication-candidate.txt"
git update-ref refs/heads/t323-reviewed "$candidate"
git merge-base --is-ancestor "$OLD_HEAD" "$candidate"
git merge-base --is-ancestor "$MAIN" "$candidate"
# The upstream compare API established MAIN is an ancestor of LATEST.
# Shallow checkouts use that explicit merge base; no merge is applied to the PR.
set +e
git merge-tree --write-tree --merge-base="$MAIN" "$candidate" "$LATEST" > "$out/merge-tree.txt" 2> "$out/merge-tree-stderr.txt"
code=$?
set -e
printf '%s\n' "$code" > "$out/merge-exit.txt"
test "$code" -eq 0
merged=$(head -n 1 "$out/merge-tree.txt")
test "$(git cat-file -t "$merged")" = tree
git diff --check "$LATEST" "$merged"
git diff --name-only "$LATEST" "$merged" > "$out/merged-changed-files.txt"
cmp "$out/changed-files.txt" "$out/merged-changed-files.txt"
git diff --no-ext-diff --binary --full-index "$LATEST" "$merged" > "$out/latest-merge.patch"
git diff --no-ext-diff --binary --full-index "$MAIN" "$candidate" > "$out/published.patch"
cmp "$input/reviewed-candidate.patch" "$out/published.patch"
# No removed source lines and exact same added lines in each file, ignoring only hunk positions.
python3 -I - "$out" <<'PY'
import pathlib,sys
out=pathlib.Path(sys.argv[1])
def payload(p):
    files={}
    for line in p.read_text().splitlines():
        if line.startswith("diff --git "):
            key=line.split(" b/",1)[1]
            assert key not in files
            files[key]=[]
        elif line.startswith("+") and not line.startswith("+++ "):
            files[key].append(line)
        elif line.startswith("-") and not line.startswith("--- "):
            raise AssertionError(("unexpected deletion", key,line))
    return files
assert payload(out/"published.patch")==payload(out/"latest-merge.patch")
PY
printf '%s\n' "$LATEST" "$merged" > "$out/latest-merge-identity.txt"
printf '%s\n' 'PASS: exact tested tree, preserved old PR ancestry, clean merge and identical W23 additions on pinned latest main; no new runtime tests' > "$out/result.txt"
