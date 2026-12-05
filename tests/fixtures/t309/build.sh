#!/usr/bin/env bash
set -euo pipefail
phase="${1:?}"
test "$phase" = warm
root="$RUNNER_TEMP/t316"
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
input="$root/input"
(cd "$input" && sha256sum --check SHA256SUMS) | tee "$out/input-check.txt"
grep -Fx 'PASS: static integration only; no functional or visual tests executed' "$input/result.txt"
printf '%s  %s\n' f6126ee008e490f07163e1fa8338a182ee4bf72cc9444f517deeb7bd0f2870b3 "$input/reviewed-candidate.patch" | sha256sum --strict -c
test -s "$input/reviewed-candidate.patch"
git init "$src"
cd "$src"
git config core.autocrlf false
git config core.logAllRefUpdates true
git config user.name 'SolidCraft validation'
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
git commit --no-gpg-sign -m 'Reproduce reviewed W23 tests on newer Main'
test "$(git rev-parse HEAD)" = "$CANDIDATE_COMMIT"
test "$(git rev-parse HEAD^)" = "$MAIN"
test -z "$(git status --porcelain --untracked-files=no)"
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
test "$(git diff --name-only "$MAIN" HEAD | wc -l)" -eq 9
python3 -I tests/fixtures/w23-assembly-sheet/validate.py | tee "$out/fixture-validator.log"
cp "$input/native-tests.json" "$out/native-tests.json"
cp "$out/native-tests.json" "$root/native-tests.json"

cd "$src"
test "$(git rev-parse HEAD)" = "$CANDIDATE_COMMIT"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test "$(git rev-parse HEAD^)" = "$MAIN"
test -z "$(git status --porcelain --untracked-files=no)"
git diff --check "$MAIN" HEAD
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
cp "$root/native-tests.json" "$out/"
{ rustc -vV; cargo -V; uname -m; getconf GNU_LIBC_VERSION; printf '%s\n' "${ImageOS:-unknown}/${ImageVersion:-unknown}" "$CARGO_HOME" "$CARGO_TARGET_DIR" "$RUSTC_WRAPPER"; } > "$out/runtime-identity.txt"
GITHUB_ENV="$out/build-jobs.env" bash scripts/ci/build-jobs.sh | tee "$out/build-jobs.txt"
if [[ -f "$out/build-jobs.env" ]]; then
    jobs=$(sed -n 's/^CARGO_BUILD_JOBS=\([0-9][0-9]*\)$/\1/p' "$out/build-jobs.env")
    [[ "$jobs" =~ ^[1-9][0-9]*$ ]]
    export CARGO_BUILD_JOBS="$jobs"
fi
cargo nextest --version | tee "$out/nextest.txt"
grep -Eq '^cargo-nextest 0\.9\.150( |$)' "$out/nextest.txt"
{ date -u; nproc; free -m; df -m .; printf 'CARGO_BUILD_JOBS=%s\n' "$CARGO_BUILD_JOBS"; } > "$out/runtime.txt"
(while :; do { date -u +%FT%TZ; free -m; df -m .; } | tee -a "$out/resources.log"; sleep 30; done) &
monitor=$!
trap 'kill "$monitor" 2>/dev/null || true; wait "$monitor" 2>/dev/null || true' EXIT
driver="$GITHUB_WORKSPACE/tests/fixtures/t309/driver.py"
date -u +%FT%TZ > "$out/start.txt"
cmd=(cargo build --profile ci --locked -p solidcraft-kernel -p craft-plugin-wasm --features craft-plugin-wasm/test-support --lib -vv)
set +e
nice -n 10 python3 -I "$driver" "${cmd[@]}" 2>&1 | tee "$out/build.log"
codes=("${PIPESTATUS[@]}")
set -e
printf '%s\n' "${codes[0]}" > "$out/build-exit.txt"
printf '%s\n' "${codes[1]}" > "$out/tee-exit.txt"
date -u +%FT%TZ > "$out/end.txt"
test "${codes[0]}" -eq 0
test "${codes[1]}" -eq 0
grep -Fx T309_PROCESS_GROUP_QUIESCENT "$out/build.log"
test "$(git rev-parse HEAD)" = "$CANDIDATE_COMMIT"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test -z "$(git status --porcelain --untracked-files=no)"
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
