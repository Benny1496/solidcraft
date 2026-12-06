#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t333-results"
payload="$RUNNER_TEMP/t333-archive"
input="$RUNNER_TEMP/t333-input"
mkdir -p "$out" "$payload"
test "$PWD" = /home/runner/work/solidcraft/solidcraft
test "$CARGO_TARGET_DIR" = "$PWD/target"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test "$(git rev-parse HEAD^)" = "$MAIN_NEW"
test -z "$(git status --porcelain --untracked-files=no)"
git show -s --format='%H%n%T%n%P' HEAD | tee "$out/candidate.txt"
{ date -u; rustc -vV; cargo -V; cargo nextest --version; free -h; df -h .; echo "CARGO_BUILD_JOBS=$CARGO_BUILD_JOBS"; printf 'workspace=%s\ntarget=%s\n' "$PWD" "$CARGO_TARGET_DIR"; } | tee "$out/runtime.txt"
grep -Eq '^cargo-nextest 0\.9\.150( |$)' "$out/runtime.txt"
cp "$input/expected-tests.txt" "$out/expected-tests.txt"
test "$(sort -u "$out/expected-tests.txt" | wc -l)" -eq 20
printf '%s\n' 'cargo nextest archive -p solidcraft-ui-egui --lib --cargo-profile ci --locked --cargo-verbose --archive-file <payload>/ui-tests.tar.zst' | tee "$out/build-command.txt"
(while :; do { date -u; free -m; df -m .; cat /proc/pressure/{cpu,memory,io}; } | tee -a "$out/resources.log"; sleep 60; done) &
monitor=$!
trap 'kill "$monitor" 2>/dev/null || true; wait "$monitor" 2>/dev/null || true' EXIT
set +e
cargo nextest archive -p solidcraft-ui-egui --lib --cargo-profile ci --locked --cargo-verbose --archive-file "$payload/ui-tests.tar.zst" 2>&1 | tee "$out/build.log"
codes=("${PIPESTATUS[@]}")
set -e
printf '%s\n' "${codes[0]}" > "$out/archive-exit.txt"
printf '%s\n' "${codes[1]}" > "$out/tee-exit.txt"
test "${codes[0]}" -eq 0
test "${codes[1]}" -eq 0
test -s "$payload/ui-tests.tar.zst"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test -z "$(git status --porcelain --untracked-files=no)"
cp "$out/candidate.txt" "$out/runtime.txt" "$out/expected-tests.txt" "$payload/"
cp "$input/merged-pr.patch" "$payload/source.patch"
cp "$input/merged-pr-files.txt" "$payload/"
git show -s --format='%cI' HEAD > "$payload/commit-date.txt"
git rev-parse HEAD:Cargo.lock HEAD:.config/nextest.toml HEAD:rust-toolchain.toml > "$payload/source-blobs.txt"
printf '%s\n' 'solidcraft-ui-egui --lib; default features; locked; ci; cargo-nextest 0.9.150; /home/runner/work/solidcraft/solidcraft' > "$payload/scope.txt"
stat -c '%s' "$payload/ui-tests.tar.zst" > "$out/archive-size.txt"
# Archive file plus metadata are sealed before any selection/functional grading.
(cd "$payload"; find . -maxdepth 1 -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS; sha256sum --strict -c SHA256SUMS)
cp "$payload/SHA256SUMS" "$out/archive-manifest.txt"
printf '%s\n' 'BUILD PASS: compiled and sealed UI test archive for exact T332 integration tree; zero functional tests executed.' | tee "$out/build-result.txt"
