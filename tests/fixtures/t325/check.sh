#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t325/results"
src="$RUNNER_TEMP/t325-source"
bundle="$GITHUB_WORKSPACE/tests/fixtures/t325/bundle.json"
mkdir -p "$out"
test "$(git hash-object "$bundle")" = "$BUNDLE_BLOB"
git init "$src"
git -C "$src" config core.autocrlf false
git -C "$src" fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/Benny1496/solidcraft.git "$PR_HEAD"
git -C "$src" checkout --detach "$PR_HEAD"
cd "$src"
test "$(git rev-parse HEAD)" = "$PR_HEAD"
test -z "$(git status --porcelain)"
python3 -I "$GITHUB_WORKSPACE/tests/fixtures/t325/static.py" "$src" "$bundle" "$out" | tee "$out/static.log"
rustfmt --edition 2024 --config skip_children=true crates/engine/src/cmd/drawing_balloon_tests.rs
cargo fmt --all -- --check 2>&1 | tee "$out/format.log"
git diff --check
git diff --name-only > "$out/changed-files.txt"
cmp "$out/expected-files.txt" "$out/changed-files.txt"
git diff --binary --full-index HEAD > "$out/reviewed-candidate.patch"
git add -- crates/engine/src/cmd/drawing_balloon_tests.rs tests/fixtures/w23-assembly-sheet/{README.md,cases.json,validate.py}
git -c user.name='SolidCraft validation' -c user.email='validation@example.invalid' commit -m 'test(drawings): clarify W23 recipe bindings and tighten fixture validation'
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
git diff --check HEAD^ HEAD
test -z "$(git status --porcelain)"
root="$RUNNER_TEMP/t325"
input="$root/input"
(cd "$input"; sha256sum --strict -c SHA256SUMS)
printf '%s  %s\n' 74b31fb341fcefde9413254c23f74cb0198811e1a553462635af8bb1a400d69e "$input/solidcraft-cli" | sha256sum --strict -c
cmp "$input/assembly.json" "$src/tests/fixtures/w23-assembly-sheet/assembly.json"
printf '%s\n' d9811784899041b8ce37e4d2667591b03d18b157 9af52e38dbeb861f90e95e34319a23239b050dbf 9d9783d4ed0a18c3311201a618b34905e79a8a38 | cmp - "$input/candidate.txt"
chmod +x "$input/solidcraft-cli"
ldd "$input/solidcraft-cli" > "$out/ldd.txt"
if grep -F 'not found' "$out/ldd.txt"; then exit 1; fi
xvfb-run -a python3 -I "$GITHUB_WORKSPACE/tests/fixtures/t325/replay.py" "$input/solidcraft-cli" "$src/tests/fixtures/w23-assembly-sheet" "$out/replay" 2>&1 | tee "$out/replay.log"
test -s "$out/replay/checks.json"
printf '%s\n' 'PASS: static contract, 15 fault injections, format, exact corrected recipe replay, and existing-balloon visibility via verified T319 CLI. Extended native Rust test not compiled; desktop acceptance not claimed.' > "$out/result.txt"
