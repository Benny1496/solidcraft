#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t328-results"
input="$RUNNER_TEMP/t328-input"
mkdir -p "$out"
(cd "$input"; sha256sum --strict -c SHA256SUMS) | tee "$out/t327-check.txt"
printf '%s\n' aa9927e6ff133bf0e6ca28f2643014dd632388bc 700191d1ab4dcbd8d6ca5120d76ce4b569387976 02c6a7cc482a992745b47ebfcdcc96bdcd586a4c | cmp - "$input/candidate.txt"
grep -Fx 'PASS: T324 exact base, combined scope, formatting, static wiring and 12 exact-source isolated status/update tests. Native record bridge, deferred update and full UI/M2 tests remain pending.' "$input/result.txt"
git fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/Benny1496/solidcraft.git "$PR_HEAD"
git switch --detach FETCH_HEAD
test "$(git rev-parse HEAD)" = "$PR_HEAD"
test -z "$(git status --porcelain)"
git apply --check --index "$input/reviewed-candidate.patch"
git apply --index "$input/reviewed-candidate.patch"
test "$(git write-tree)" = "$TESTED_TREE"
git diff --cached --check
git diff --cached --name-only > "$out/changed-files.txt"
cmp "$input/all-changed-files.txt" "$out/changed-files.txt"
test "$(wc -l < "$out/changed-files.txt")" -eq 9
git -c user.name='SolidCraft validation' -c user.email='validation@example.invalid' commit -m 'T328 exact T327 combined review candidate'
test "$(git rev-parse HEAD^{tree})" = "$TESTED_TREE"
test "$(git rev-parse HEAD^)" = "$PR_HEAD"
test -z "$(git status --porcelain)"
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
git diff --binary --full-index "$PR_HEAD" HEAD > "$out/reviewed-candidate.patch"
cmp "$input/reviewed-candidate.patch" "$out/reviewed-candidate.patch"
cargo fmt --all -- --check 2>&1 | tee "$out/format.log"
# The entire workspace must be free of old status inspection APIs, not just the changed modules.
if git grep -nE 'with_inspections|pending_inspections|accept_inspections?|dimensions_to_inspect' -- crates; then
    echo 'Obsolete status API still referenced; review required' >&2
    exit 1
fi
