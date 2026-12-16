#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/pr16310-m1"
cd "$RUNNER_TEMP/pr16310-source"
main=76441fa1f66087b3757a432401cbba0636aa45bd
tree=bb7a2f70b68d31fa80494e75ffe577dc01a4827d
run_gate() {
  local name="$1" limit="$2" rc=0 start=$SECONDS
  shift 2
  printf '%q ' "$@" > "$out/$name.command"
  printf '\n' >> "$out/$name.command"
  timeout --signal=TERM --kill-after=20s "$limit" "$@" > "$out/$name.stdout.log" 2> "$out/$name.stderr.log" || rc=$?
  printf 'command=%s\nseconds=%s\n' "$rc" "$((SECONDS-start))" > "$out/$name.exit"
  printf '%s exit=%s seconds=%s\n' "$name" "$rc" "$((SECONDS-start))"
  tail -n 25 "$out/$name.stdout.log"
  tail -n 25 "$out/$name.stderr.log" >&2
  return "$rc"
}
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
[[ "$(git merge-base HEAD origin/main)" == "$main" ]]
[[ "$(rustc --version | cut -d' ' -f2)" == 1.99.1 ]]
[[ -z "$(git status --porcelain --untracked-files=all)" ]]
export CARGO_BUILD_JOBS=4
run_gate xtask-build 720 cargo build -p xtask --locked
sha256sum target/debug/xtask > "$out/xtask-binary.sha256"
failed=0
check() { run_gate "$@" || failed=1; }
check assets 180 cargo xtask assets
check package-includes 240 cargo xtask package-includes
check package-includes-unit 360 cargo test -p xtask package_includes --locked
check layers 240 cargo xtask layers
check ui-containers 240 cargo xtask ui-containers
check ui-containers-unit 180 cargo test -p xtask ui_containers --locked
check ui-modules 240 cargo xtask ui-modules
check ui-modules-unit 180 cargo test -p xtask ui_modules --locked
check lists 240 cargo xtask lists
check i18n 240 cargo xtask i18n --check --no-registry
check app-geometry 300 cargo xtask app-geometry
check app-geometry-unit 240 cargo test -p xtask app_geometry --locked
check ui-text-ids 240 cargo xtask ui-text-ids
check ui-text-ids-unit 180 cargo test -p xtask ui_text_ids --locked
run_gate final-binary 60 sha256sum -c "$out/xtask-binary.sha256"
run_gate final-status 60 git status --porcelain --untracked-files=all
[[ ! -s "$out/final-status.stdout.log" ]]
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
[[ "$(git merge-base HEAD origin/main)" == "$main" ]]
run_gate final-diff 60 git diff --exit-code HEAD
run_gate final-memory 60 free -m
run_gate final-disk 60 df -h .
[[ "$failed" == 0 ]]
printf '%s\n' 'PASS: 8 selected repository groups / 14 checks; no Engine or UI functional tests' > "$out/m1b-result.txt"
