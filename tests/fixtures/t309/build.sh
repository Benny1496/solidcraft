#!/usr/bin/env bash
set -euo pipefail
phase="${1:?}"
test "$phase" = final
root="$RUNNER_TEMP/t326"
out="$root/results-$phase"
src="$RUNNER_TEMP/t309-source"
export CARGO_HOME="$RUNNER_TEMP/t309-cargo"
export CARGO_TARGET_DIR="$src/target"
export RUSTC_WRAPPER="$GITHUB_WORKSPACE/tests/fixtures/t309/rustc-gate.sh"
export T309_GATE=0
export T310_FINAL_ONLY=0
export T310_UNEXPECTED_MARKER="$out/unexpected-compiler.txt"
export CARGO_TERM_COLOR=never
export T309_GATE_MARKER="$out/gate.txt"
mkdir -p "$out" "$CARGO_HOME"
test "$src" = /home/runner/work/_temp/t309-source
chmod +x "$RUSTC_WRAPPER"
input="$root/checkpoint-input"
prev=preflight
expected_run=47565484425/1
printf '%s  %s\n' 2b65698374ab1ef0179d0a3529c1bec8aa2469a3cffb162cdf0e6ccb18b0f3fd "$input/build.tar.zst" | sha256sum --check
test "$(stat -c '%s' "$input/build.tar.zst")" = 1998519431
(cd "$input" && sha256sum --strict --check SHA256SUMS) | tee "$out/checkpoint-check.txt"
test "$(cat "$input/phase.txt")" = "$prev"
test "$(cat "$input/run.txt")" = "$expected_run"
printf '%s\n' "$CANDIDATE_COMMIT" "$CANDIDATE_TREE" "$MAIN" | cmp - "$input/candidate.txt"
test ! -e "$src"
test ! -e "$CARGO_HOME/registry"
tar --zstd --no-same-owner -xf "$input/build.tar.zst" -C "$RUNNER_TEMP"
cp "$input/native-tests.json" "$root/native-tests.json"

cd "$src"
test "$(git rev-parse HEAD)" = "$CANDIDATE_COMMIT"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test "$(git rev-parse HEAD^)" = "$MAIN"
test -z "$(git status --porcelain --untracked-files=no)"
git diff --check "$MAIN" HEAD
review="$root/review-input"
(cd "$review"; sha256sum --strict -c SHA256SUMS) | tee "$out/review-check.txt"
printf '%s\n' 18f513a7fbfb9a485ead32ce8ad6ead38324a75e ee855e9b9c982bcf27a84d5bd761e7b8aad7ccc1 624b3c70728a6f4b1f2ec11cd4f2ddc2d3c9eed0 | cmp - "$review/candidate.txt"
grep -Fx 'PASS: static contract, 15 fault injections, format, exact corrected recipe replay, and existing-balloon visibility via verified T319 CLI. Extended native Rust test not compiled; desktop acceptance not claimed.' "$review/result.txt"
expected_changes=$(printf '%s\n' crates/engine/src/cmd/drawing_balloon_tests.rs tests/fixtures/w23-assembly-sheet/README.md tests/fixtures/w23-assembly-sheet/cases.json tests/fixtures/w23-assembly-sheet/validate.py)
test "$(cat "$review/changed-files.txt")" = "$expected_changes"
old="$CANDIDATE_COMMIT"
git apply --check --index "$review/reviewed-candidate.patch"
git apply --index "$review/reviewed-candidate.patch"
test "$(git diff --cached --name-only)" = "$expected_changes"
test "$(git write-tree)" = ee855e9b9c982bcf27a84d5bd761e7b8aad7ccc1
git diff --cached --check
git -c user.name='SolidCraft test runner' -c user.email='solidcraft-test@localhost' commit --amend --no-edit
export CANDIDATE_COMMIT=$(git rev-parse HEAD)
export CANDIDATE_TREE=$(git rev-parse HEAD^{tree})
test "$CANDIDATE_TREE" = ee855e9b9c982bcf27a84d5bd761e7b8aad7ccc1
test "$(git rev-parse HEAD^)" = "$MAIN"
test "$(git diff --name-only "$old" HEAD)" = "$expected_changes"
test -z "$(git status --porcelain --untracked-files=no)"
git diff --check "$MAIN" HEAD
git diff --binary --full-index "$old" HEAD > "$out/review-only.patch"
cmp "$review/reviewed-candidate.patch" "$out/review-only.patch"
python3 -I tests/fixtures/w23-assembly-sheet/validate.py | tee "$out/fixtures.log"
printf 'CANDIDATE_COMMIT=%s\nCANDIDATE_TREE=%s\n' "$CANDIDATE_COMMIT" "$CANDIDATE_TREE" >> "$GITHUB_ENV"
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
git diff --binary --full-index "$MAIN" HEAD > "$out/reviewed-candidate.patch"
git diff --name-only "$MAIN" HEAD > "$out/changed-files.txt"
test "$(wc -l < "$out/changed-files.txt")" -eq 9

cp "$root/native-tests.json" "$out/"
{ rustc -vV; cargo -V; uname -m; getconf GNU_LIBC_VERSION; printf '%s\n' "${ImageOS:-unknown}/${ImageVersion:-unknown}" "$CARGO_HOME" "$CARGO_TARGET_DIR" "$RUSTC_WRAPPER"; } > "$out/runtime-identity.txt"
cmp "$input/runtime-identity.txt" "$out/runtime-identity.txt"
GITHUB_ENV="$out/build-jobs.env" bash scripts/ci/build-jobs.sh | tee "$out/build-jobs.txt"
if [[ -f "$out/build-jobs.env" ]]; then
    jobs=$(sed -n 's/^CARGO_BUILD_JOBS=\([0-9][0-9]*\)$/\1/p' "$out/build-jobs.env")
    [[ "$jobs" =~ ^[1-9][0-9]*$ ]]
    export CARGO_BUILD_JOBS="$jobs"
fi
cargo nextest --version | tee "$out/nextest.txt"
grep -Eq '^cargo-nextest 0\.9\.150( |$)' "$out/nextest.txt"
{ date -u; nproc; free -m; df -m .; printf 'CARGO_BUILD_JOBS=%s\n' "$CARGO_BUILD_JOBS"; } > "$out/runtime.txt"
(while :; do {
    date -u +%FT%TZ
    free -m
    df -m .
    swapon --show
    cat /proc/pressure/{cpu,memory,io}
    ps -eo pid,ppid,ni,pcpu,rss,etime,comm --sort=-rss | head -n 12 || true
    if [[ -r /sys/fs/cgroup/memory.events ]]; then cat /sys/fs/cgroup/memory.events; fi
} | tee -a "$out/resources.log"; sleep 30; done) &
monitor=$!
trap 'kill "$monitor" 2>/dev/null || true; wait "$monitor" 2>/dev/null || true' EXIT
driver="$GITHUB_WORKSPACE/tests/fixtures/t309/driver.py"
date -u +%FT%TZ > "$out/start.txt"
payload="$RUNNER_TEMP/t326-archive"
mkdir -p "$payload"
export T310_FINAL_ONLY=1
export T326_REFRESH_MARKER="$out/allowed-identity-refresh.txt"
cmd=(cargo nextest archive -p solidcraft-engine --lib --cargo-profile ci --locked --cargo-verbose --archive-file "$payload/engine-tests.tar.zst")

set +e
python3 -I "$driver" nice -n 10 "${cmd[@]}" 2>&1 | tee "$out/build.log"
codes=("${PIPESTATUS[@]}")
set -e
printf '%s\n' "${codes[0]}" > "$out/build-exit.txt"
printf '%s\n' "${codes[1]}" > "$out/tee-exit.txt"
date -u +%FT%TZ > "$out/end.txt"
test "${codes[1]}" -eq 0
grep -Fx T309_PROCESS_GROUP_QUIESCENT "$out/build.log"
test "${codes[0]}" -eq 0
test ! -e "$T310_UNEXPECTED_MARKER"
if [[ -f "$T326_REFRESH_MARKER" ]]; then
    test "$(cat "$T326_REFRESH_MARKER")" = solidcraft_io
fi
test "$(git rev-parse HEAD)" = "$CANDIDATE_COMMIT"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test -z "$(git status --porcelain --untracked-files=no)"
grep -Ec '^[[:space:]]*Fresh ' "$out/build.log" > "$out/fresh-count.txt" || true
grep -Ec '^[[:space:]]*Compiling ' "$out/build.log" > "$out/compiling-count.txt" || true
test -s "$payload/engine-tests.tar.zst"
find target/ci/build -type d -path '*/solidcraft-engine-*/out/package-inputs' | sort > "$out/package-input-paths.txt"
test -s "$out/package-input-paths.txt"
find target/ci/deps -maxdepth 1 -type f -executable -name 'solidcraft_engine-*' -print0 | sort -z | xargs -0 -r sha256sum > "$out/engine-binaries.sha256"
test -s "$out/engine-binaries.sha256"
sha256sum --check "$out/engine-binaries.sha256"
cp "$out"/{candidate.txt,runtime.txt,native-tests.json,package-input-paths.txt,engine-binaries.sha256} "$payload/"
printf '%s\n' 'solidcraft-engine --lib; default features; locked; ci; cargo-nextest 0.9.150; source path t309-source' > "$payload/scope.txt"
(cd "$payload" && sha256sum engine-tests.tar.zst candidate.txt runtime.txt native-tests.json package-input-paths.txt engine-binaries.sha256 scope.txt > SHA256SUMS && sha256sum --check SHA256SUMS)
cp "$payload/SHA256SUMS" "$out/archive-manifest.txt"
stat -c '%s' "$payload/engine-tests.tar.zst" > "$out/archive-size.txt"
printf '%s\n' 'PASS: build and archive only; W23 functional and visual tests not executed' > "$out/build-result.txt"
