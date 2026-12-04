#!/usr/bin/env bash
set -euo pipefail
phase="${1:?}"
case "$phase" in warm|deps|final) ;; *) exit 64 ;; esac
root="$RUNNER_TEMP/t309"
out="$root/results-$phase"
src="$RUNNER_TEMP/t309-source"
export CARGO_HOME="$RUNNER_TEMP/t309-cargo"
export CARGO_TARGET_DIR="$src/target"
export RUSTC_WRAPPER="$GITHUB_WORKSPACE/tests/fixtures/t309/rustc-gate.sh"
export T309_GATE=0
export CARGO_TERM_COLOR=never
export T309_GATE_MARKER="$out/gate.txt"
mkdir -p "$out" "$CARGO_HOME"
test "$src" = /home/runner/work/_temp/t309-source
chmod +x "$RUSTC_WRAPPER"
if [[ "$phase" == warm ]]; then
    input="$root/input"
    (cd "$input" && sha256sum --check SHA256SUMS) | tee "$out/input-check.txt"
    grep -Fx 'PASS: static integration only; no functional or visual tests executed' "$input/result.txt"
    printf '%s\n' "$CANDIDATE_COMMIT" "$CANDIDATE_TREE" "$MAIN" | cmp - "$input/candidate.txt"
    test -s "$input/reviewed-candidate.patch"
    git init "$src"
    cd "$src"
    git config core.autocrlf false
    git config core.logAllRefUpdates true
    git config user.name 'T307 validation'
    git config user.email 'validation@example.invalid'
    git fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/tangency-labs/solidcraft.git "$MAIN"
    test "$(git rev-parse FETCH_HEAD)" = "$MAIN"
    git checkout --detach "$MAIN"
    git update-ref refs/remotes/origin/main "$MAIN"
    git apply --check --index "$input/reviewed-candidate.patch"
    git apply --index "$input/reviewed-candidate.patch"
    git diff --cached --check
    test "$(git write-tree)" = "$CANDIDATE_TREE"
    export GIT_AUTHOR_DATE="$(git show -s --format=%cI "$MAIN")"
    export GIT_COMMITTER_DATE="$GIT_AUTHOR_DATE"
    git commit --no-gpg-sign -m 'Reproduce reviewed W23 candidate on current main'
    test "$(git rev-parse HEAD)" = "$CANDIDATE_COMMIT"
    test "$(git rev-parse HEAD^)" = "$MAIN"
    test -z "$(git status --porcelain --untracked-files=no)"
    git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
    test "$(git diff --name-only "$MAIN" HEAD | wc -l)" -eq 9
    test "$(git rev-parse HEAD:Cargo.toml)" = d73934428daf9a90a9adaf5fae4df7682d09c685
    test "$(git rev-parse HEAD:crates/engine/Cargo.toml)" = da777cc3b15260df39dffa878cfa3f53e4285f6e
    test "$(git rev-parse HEAD:tests/KNOWN_FAILING_TESTS)" = a666af89c6f315e732bd5fcb3509bb15b5c4adc3
    test "$(git rev-parse HEAD:.config/nextest.toml)" = b726808f534382adad77074ec0e7d6660bf142ce
    test "$(git rev-parse HEAD:scripts/ci/build-jobs.sh)" = b7e0a9aa34cf6fd5b0e7b01409e6b1773416be0c
    python3 -I tests/fixtures/w23-assembly-sheet/validate.py | tee "$out/fixture-validator.log"
    cp "$input/native-tests.json" "$out/native-tests.json"
    cp "$out/native-tests.json" "$root/native-tests.json"
else
    prev=warm
    if [[ "$phase" == final ]]; then prev=deps; fi
    input="$root/checkpoint-input"
    (cd "$input" && sha256sum --strict --check SHA256SUMS) | tee "$out/checkpoint-check.txt"
    test "$(cat "$input/phase.txt")" = "$prev"
    test "$(cat "$input/run.txt")" = "$GITHUB_RUN_ID/$GITHUB_RUN_ATTEMPT"
    printf '%s\n' "$CANDIDATE_COMMIT" "$CANDIDATE_TREE" "$MAIN" | cmp - "$input/candidate.txt"
    test ! -e "$src"
    test ! -e "$CARGO_HOME/registry"
    tar --zstd --no-same-owner -xf "$input/build.tar.zst" -C "$RUNNER_TEMP"
    cp "$input/native-tests.json" "$root/native-tests.json"
fi
cd "$src"
test "$(git rev-parse HEAD)" = "$CANDIDATE_COMMIT"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test "$(git rev-parse HEAD^)" = "$MAIN"
test -z "$(git status --porcelain --untracked-files=no)"
git diff --check "$MAIN" HEAD
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
cp "$root/native-tests.json" "$out/"
{ rustc -vV; cargo -V; uname -m; getconf GNU_LIBC_VERSION; printf '%s\n' "${ImageOS:-unknown}/${ImageVersion:-unknown}" "$CARGO_HOME" "$CARGO_TARGET_DIR" "$RUSTC_WRAPPER"; } > "$out/runtime-identity.txt"
if [[ "$phase" != warm ]]; then
    cmp "$input/runtime-identity.txt" "$out/runtime-identity.txt"
fi
GITHUB_ENV="$out/build-jobs.env" bash scripts/ci/build-jobs.sh | tee "$out/build-jobs.txt"
if [[ -f "$out/build-jobs.env" ]]; then
    jobs=$(sed -n 's/^CARGO_BUILD_JOBS=\([0-9][0-9]*\)$/\1/p' "$out/build-jobs.env")
    [[ "$jobs" =~ ^[1-9][0-9]*$ ]]
    export CARGO_BUILD_JOBS="$jobs"
fi
cargo nextest --version | tee "$out/nextest.txt"
grep -Eq '^cargo-nextest 0\.9\.150( |$)' "$out/nextest.txt"
{ date -u; nproc; free -m; df -m .; printf 'CARGO_BUILD_JOBS=%s\n' "$CARGO_BUILD_JOBS"; } > "$out/runtime.txt"
(while :; do { date -u +%FT%TZ; free -m; df -m .; } | tee -a "$out/resources.log"; sleep 60; done) &
monitor=$!
trap 'kill "$monitor" 2>/dev/null || true; wait "$monitor" 2>/dev/null || true' EXIT
driver="$GITHUB_WORKSPACE/tests/fixtures/t309/driver.py"
date -u +%FT%TZ > "$out/start.txt"
case "$phase" in
    warm)
        cmd=(cargo build --profile ci --locked -p solidcraft-kernel -p craft-plugin-wasm --features craft-plugin-wasm/test-support --lib -vv)
        ;;
    deps)
        export T309_GATE=1
        cmd=(cargo test --profile ci --locked -p solidcraft-engine --lib --no-run -vv)
        ;;
    final)
        payload="$RUNNER_TEMP/t309-archive"
        mkdir -p "$payload"
        cmd=(cargo nextest archive -p solidcraft-engine --lib --cargo-profile ci --locked --cargo-verbose --archive-file "$payload/engine-tests.tar.zst")
        ;;
esac
set +e
python3 -I "$driver" "${cmd[@]}" 2>&1 | tee "$out/build.log"
codes=("${PIPESTATUS[@]}")
set -e
printf '%s\n' "${codes[0]}" > "$out/build-exit.txt"
printf '%s\n' "${codes[1]}" > "$out/tee-exit.txt"
date -u +%FT%TZ > "$out/end.txt"
test "${codes[1]}" -eq 0
grep -Fx T309_PROCESS_GROUP_QUIESCENT "$out/build.log"
if [[ "$phase" == deps ]]; then
    test "${codes[0]}" -eq 101
    grep -Fx 'engine test rustc intentionally not started' "$T309_GATE_MARKER"
    grep -Fx 'T309_GATE: engine test rustc intentionally not started' "$out/build.log"
    grep -F 'exit status: 86' "$out/build.log"
    grep -F 'error: could not compile ' "$out/build.log" | grep -F 'solidcraft-engine' | grep -F '(lib test)'
    if grep -E '^error(\[[^]]+\])?:' "$out/build.log" | grep -vE '^error: could not compile .solidcraft-engine. \(lib test\)'; then
        printf '%s\n' 'Unexpected compiler error; checkpoint refused' >&2
        exit 1
    fi
else
    test "${codes[0]}" -eq 0
fi
test "$(git rev-parse HEAD)" = "$CANDIDATE_COMMIT"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test -z "$(git status --porcelain --untracked-files=no)"
grep -Ec '^[[:space:]]*Fresh ' "$out/build.log" > "$out/fresh-count.txt" || true
grep -Ec '^[[:space:]]*Compiling ' "$out/build.log" > "$out/compiling-count.txt" || true
if [[ "$phase" != final ]]; then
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
else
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
    printf '%s\n' 'PASS: build and archive only; W23 functional and visual tests not executed' > "$out/result.txt"
fi
