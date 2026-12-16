#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/pr16310-m1"
cd "$RUNNER_TEMP/pr16310-source"
main=76441fa1f66087b3757a432401cbba0636aa45bd
tree=bb7a2f70b68d31fa80494e75ffe577dc01a4827d
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
[[ "$(git merge-base HEAD origin/main)" == "$main" ]]
[[ -z "$(git status --porcelain --untracked-files=all)" ]]
[[ ! -e target/ci ]]
rustc -Vv > "$out/rustc-build.txt"
cargo -V > "$out/cargo-build.txt"
[[ "$(rustc --version | cut -d' ' -f2)" == 1.99.1 ]]
sha256sum Cargo.toml Cargo.lock crates/geom/Cargo.toml crates/kernel-solidcore/Cargo.toml > "$out/build-inputs.sha256"
free -h > "$out/build-resources-before.txt"
df -h >> "$out/build-resources-before.txt"
export CARGO_BUILD_JOBS=4 CARGO_INCREMENTAL=0
start=$SECONDS
rc=0
timeout --signal=TERM --kill-after=20s 22m cargo build --locked -p solidcraft-geom -p solidcraft-kernel-solidcore --lib --profile ci --message-format=json-render-diagnostics > "$out/build.stdout.jsonl" 2> "$out/build.stderr.log" || rc=$?
printf 'cargo=%s\nseconds=%s\n' "$rc" "$((SECONDS-start))" > "$out/build.exit"
tail -n 40 "$out/build.stderr.log"
[[ "$rc" == 0 ]]
python3 -I - "$out/build.stdout.jsonl" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
assert [r['success'] for r in rows if r.get('reason') == 'build-finished'] == [True]
for name in ('solidcraft_geom', 'solidcraft_kernel_solidcore'):
    artifacts = [r for r in rows if r.get('reason') == 'compiler-artifact' and r['target']['name'] == name and 'lib' in r['target']['kind']]
    assert artifacts and any(not r['fresh'] for r in artifacts), name
print('PASS: both fresh library targets and Cargo build-finished true')
PY
sha256sum target/ci/libsolidcraft_geom.rlib target/ci/libsolidcraft_kernel_solidcore.rlib > "$out/library-sha256.txt"
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/target-sha256.txt"
sha256sum -c "$out/build-inputs.sha256" > "$out/build-inputs-final.log"
[[ -z "$(git status --porcelain --untracked-files=all)" ]]
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
git diff --exit-code HEAD
free -h > "$out/build-resources-after.txt"
df -h >> "$out/build-resources-after.txt"
printf '%s\n' 'PASS: fresh geometry/kernel libraries; no functional tests' > "$out/m2a-result.txt"
