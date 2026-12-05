#!/usr/bin/env bash
set -euo pipefail
phase="${1:?}"
test "$phase" = preflight
root="$RUNNER_TEMP/t321"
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
expected_run=47527660923/1
printf '%s  %s\n' 007843e4cebc534a04023aafa27e0040b023953cb5992c646a698163c46c0a23 "$input/build.tar.zst" | sha256sum --check
test "$(stat -c '%s' "$input/build.tar.zst")" = 1998127832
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
git show -s --format='%H%n%T%n%P' HEAD > "$out/original-candidate.txt"
old="$CANDIDATE_COMMIT"
python3 -I "$GITHUB_WORKSPACE/tests/fixtures/t321/layout.py" "$src"
cargo fmt --all
expected_changes=$(printf '%s\n' crates/engine/src/cmd/drawing_table_tests.rs tests/fixtures/w23-assembly-sheet/README.md tests/fixtures/w23-assembly-sheet/cases.json)
test "$(git diff --name-only)" = "$expected_changes"
git diff --check
git diff --binary --full-index > "$out/layout-only.patch"
cargo fmt --all -- --check 2>&1 | tee "$out/format.log"
python3 -I tests/fixtures/w23-assembly-sheet/validate.py | tee "$out/fixtures.log"
git add -- crates/engine/src/cmd/drawing_table_tests.rs tests/fixtures/w23-assembly-sheet/README.md tests/fixtures/w23-assembly-sheet/cases.json
git -c user.name='SolidCraft test runner' -c user.email='solidcraft-test@localhost' commit --amend --no-edit
export CANDIDATE_COMMIT=$(git rev-parse HEAD)
export CANDIDATE_TREE=$(git rev-parse HEAD^{tree})
test "$CANDIDATE_TREE" = 8cf1b26f1a93911f57714f4d4dc24dfc213255c1
test "$(git rev-parse HEAD^)" = "$MAIN"
test "$(git diff --name-only "$old" HEAD)" = "$expected_changes"
test -z "$(git status --porcelain --untracked-files=no)"
git diff --check "$MAIN" HEAD
git diff --name-only "$MAIN" HEAD > "$out/changed-files.txt"
test "$(wc -l < "$out/changed-files.txt")" -eq 9
git diff --binary --full-index "$MAIN" HEAD > "$out/reviewed-candidate.patch"
printf 'CANDIDATE_COMMIT=%s\nCANDIDATE_TREE=%s\n' "$CANDIDATE_COMMIT" "$CANDIDATE_TREE" >> "$GITHUB_ENV"
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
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
payload="$root/probe-archive"
mkdir -p "$payload"
if [[ "$phase" == preflight ]]; then
    export T309_GATE=1
else
    export T310_FINAL_ONLY=1
fi
cmd=(cargo nextest archive -p solidcraft-engine --lib --cargo-profile ci --locked --cargo-verbose --archive-file "$payload/engine-tests.tar.zst")

set +e
nice -n 10 python3 -I "$driver" "${cmd[@]}" 2>&1 | tee "$out/build.log"
codes=("${PIPESTATUS[@]}")
set -e
printf '%s\n' "${codes[0]}" > "$out/build-exit.txt"
printf '%s\n' "${codes[1]}" > "$out/tee-exit.txt"
date -u +%FT%TZ > "$out/end.txt"
test "${codes[1]}" -eq 0
grep -Fx T309_PROCESS_GROUP_QUIESCENT "$out/build.log"
if [[ "$phase" == preflight ]]; then
    test "${codes[0]}" -eq 101
    grep -Fx 'engine test rustc intentionally not started' "$T309_GATE_MARKER"
    grep -Fx 'T309_GATE: engine test rustc intentionally not started' "$out/build.log"
    grep -F 'exit status: 86' "$out/build.log"
    grep -F 'error: could not compile ' "$out/build.log" | grep -F 'solidcraft-engine' | grep -F '(lib test)'
    # Accept only the two exact diagnostics emitted by the deliberate pre-engine gate.
    cat > "$out/expected-errors.txt" <<'T310_EXPECTED_ERRORS'
error: could not compile `solidcraft-engine` (lib test)
error: command `/home/runner/.rustup/toolchains/1.99.1-x86_64-unknown-linux-gnu/bin/cargo '--color=never' test --no-run '--message-format=json-render-diagnostics' '--package=solidcraft-engine' --lib '--profile=ci' --locked --verbose` exited with code 101
T310_EXPECTED_ERRORS
    grep '^error' "$out/build.log" > "$out/observed-errors.txt"
    if ! cmp "$out/expected-errors.txt" "$out/observed-errors.txt"; then
        printf '%s\n' 'Unexpected compiler error; checkpoint refused' >&2
        exit 1
    fi
else
    test "${codes[0]}" -eq 0
    test ! -e "$T310_UNEXPECTED_MARKER"
fi
test "$(git rev-parse HEAD)" = "$CANDIDATE_COMMIT"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test -z "$(git status --porcelain --untracked-files=no)"
grep -Ec '^[[:space:]]*Fresh ' "$out/build.log" > "$out/fresh-count.txt" || true
grep -Ec '^[[:space:]]*Compiling ' "$out/build.log" > "$out/compiling-count.txt" || true
if [[ "$phase" != final ]]; then
    test ! -e "$payload/engine-tests.tar.zst"
    payload="$root/checkpoint-$phase"
    mkdir -p "$payload"
    test -d target/ci/deps
    test -d "$CARGO_HOME/registry"
    test "$(df -PB1 . | awk 'END {print $4}')" -ge 10737418240
    entries=(t309-source t309-cargo/registry)
    if [[ -d "$CARGO_HOME/git" ]]; then entries+=(t309-cargo/git); fi
    tar --format=pax -I 'zstd -T2 -3' -cf "$payload/build.tar.zst" -C "$RUNNER_TEMP" "${entries[@]}"
    test -s "$payload/build.tar.zst"
    zstd -t "$payload/build.tar.zst"
    cp "$out"/{candidate.txt,runtime-identity.txt,native-tests.json} "$payload/"
    printf '%s\n' "$phase" > "$payload/phase.txt"
    printf '%s\n' "$GITHUB_RUN_ID/$GITHUB_RUN_ATTEMPT" > "$payload/run.txt"
    (cd "$payload" && sha256sum build.tar.zst candidate.txt runtime-identity.txt native-tests.json phase.txt run.txt > SHA256SUMS && sha256sum --strict --check SHA256SUMS)
    cp "$payload/SHA256SUMS" "$out/checkpoint-manifest.txt"
    stat -c '%s' "$payload/build.tar.zst" > "$out/checkpoint-size.txt"
    printf '%s\n' "PASS: $phase build boundary; no functional tests executed" > "$out/result.txt"
fi
