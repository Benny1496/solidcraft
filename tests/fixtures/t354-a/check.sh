#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t354-a"
pin=44480b7eb9fac98a2be3b4cbd3c73fe49b0f1aa3
mkdir -p "$out"
run_gate() {
  local name="$1" rc=0 log_rc=0
  shift
  "$@" > "$out/$name.stdout.log" 2> "$out/$name.stderr.log" || rc=$?
  cat "$out/$name.stdout.log" || log_rc=$?
  cat "$out/$name.stderr.log" >&2 || log_rc=$?
  printf 'command=%s\nlog_replay=%s\n' "$rc" "$log_rc" > "$out/$name.exit"
  if [ "$log_rc" != 0 ]; then return 125; fi
  return "$rc"
}
case "$1" in
preflight)
  git rev-parse HEAD > "$out/workflow-source.txt"
  cd "$out"
  printf '%s\n' 'dededef9eb8dd78537a3ba125c2f823fe10263b2cdbdb3d94389ca23641fc348  candidate.patch' '539f7cfa069e167e7e452779f8c56ba482e9c8482e229178632016e35a634936  original.patch' '433f5cfe5e4151c9eeb7db60cd64ef77aa14e795241aadc8bb35079c596b9351  inputs.json' > input-manifest.sha256
  run_gate inputs sha256sum -c input-manifest.sha256
  cd "$GITHUB_WORKSPACE"
  run_gate fetch timeout --signal=TERM --kill-after=20s 8m git fetch --depth=2 --no-tags https://github.com/tangency-labs/solidcraft.git "$pin"
  run_gate checkout git switch --detach FETCH_HEAD
  test "$(git rev-parse HEAD)" = "$pin"
  git update-ref refs/remotes/origin/main "$pin"
  git rev-parse HEAD HEAD^{tree} > "$out/source.txt"
  run_gate base python3 -I "$out/verify.py" base "$out" "$pin"
  run_gate patch-check git apply --index --check "$out/candidate.patch"
  run_gate patch-apply git apply --index "$out/candidate.patch"
  run_gate diff-check git diff --cached --check
  git diff --cached --name-only | sort > "$out/changed-files.txt"
  run_gate paths diff -u "$out/expected-paths.txt" "$out/changed-files.txt"
  git diff --cached --numstat > "$out/numstat.txt"
  awk '{a+=$1; d+=$2; n++} END {exit !(n==5 && a==726 && d==65)}' "$out/numstat.txt"
  git diff --cached --binary > "$out/applied.patch"
  run_gate reverse-check git apply --index --reverse --check "$out/candidate.patch"
  run_gate reverse-apply git apply --index --reverse "$out/candidate.patch"
  run_gate reverse-index git diff --cached --exit-code "$pin"
  run_gate reverse-worktree git diff --exit-code
  run_gate reapply git apply --index "$out/candidate.patch"
  run_gate candidate python3 -I "$out/verify.py" candidate "$out" "$pin"
  run_gate commit git -c user.name='SolidCraft isolated test' -c user.email='test@invalid.example' -c commit.gpgsign=false commit -m 'test: W23 T354-A isolated validation snapshot'
  test "$(git rev-parse HEAD^)" = "$pin"
  git rev-parse HEAD HEAD^{tree} > "$out/candidate.txt"
  git diff --name-only -z "$pin" HEAD > "$out/changed-paths.nul"
  run_gate clean-pre git diff --exit-code HEAD
  git status --porcelain --untracked-files=all > "$out/pre-git-status.txt"
  test ! -s "$out/pre-git-status.txt"
  printf '%s\n' 'PASS: static reconstruction and source inventory' > "$out/preflight.txt"
  ;;
checks)
  test -s "$out/preflight.txt"
  rustc -Vv > "$out/rustc.txt"
  cargo -V > "$out/cargo.txt"
  rustfmt --version > "$out/rustfmt.txt"
  test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
  fmt=0; meta=0; affected=0; owners=0; scope=0
  run_gate format timeout --signal=TERM --kill-after=20s 5m cargo fmt --all -- --check || fmt=$?
  run_gate metadata timeout --signal=TERM --kill-after=20s 6m cargo metadata --locked --no-deps --format-version 1 || meta=$?
  if [ "$meta" = 0 ]; then
    cp "$out/metadata.stdout.log" "$out/cargo-metadata.json"
    run_gate affected python3 -I scripts/ci/affected.py --paths "$out/changed-paths.nul" --metadata "$out/cargo-metadata.json" || affected=$?
    run_gate owners python3 -I scripts/ci/affected.py --owners --paths "$out/changed-paths.nul" --metadata "$out/cargo-metadata.json" || owners=$?
    if [ "$affected" = 0 ] && [ "$owners" = 0 ]; then
      run_gate scope python3 -I "$out/verify.py" scope "$out" "$pin" || scope=$?
    else scope=125; fi
  else affected=125; owners=125; scope=125; fi
  integrity=0
  run_gate final-hashes sha256sum -c "$out/source-sha256.txt" || integrity=$?
  git status --porcelain --untracked-files=all > "$out/final-git-status.txt"
  test ! -s "$out/final-git-status.txt" || integrity=1
  test "$(git rev-parse HEAD^{tree})" = "$(tail -n1 "$out/candidate.txt")" || integrity=1
  printf 'format=%s\nmetadata=%s\naffected=%s\nowners=%s\nscope=%s\nintegrity=%s\n' "$fmt" "$meta" "$affected" "$owners" "$scope" "$integrity" > "$out/gates.exit"
  test "$fmt$meta$affected$owners$scope$integrity" = 000000
  printf '%s\n' 'PASS: T354-A exact test-only candidate, format, inventory and affected scope; no builds or functional tests' > "$out/result.txt"
  ;;
*) exit 2 ;;
esac
