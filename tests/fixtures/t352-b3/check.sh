#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t352-b3"
mkdir -p "$out"
pin=3986ed37f32ac94b6400a18261373e9537fc2de1
run_gate() {
  local name="$1" errpid err_rc
  shift
  local fifo="$out/$name.stderr.fifo"
  mkfifo "$fifo"
  tee "$out/$name.stderr.log" < "$fifo" >&2 &
  errpid=$!
  set +e
  "$@" 2> "$fifo" | tee "$out/$name.stdout.log"
  local codes=("${PIPESTATUS[@]}")
  wait "$errpid"
  err_rc=$?
  set -e
  rm -f "$fifo"
  printf 'command=%s\nstdout_tee=%s\nstderr_tee=%s\n' "${codes[0]}" "${codes[1]}" "$err_rc" > "$out/$name.exit"
  test "${codes[0]}" = 0 && test "${codes[1]}" = 0 && test "$err_rc" = 0
}
cp tests/fixtures/t352-b1/{candidate.patch,inputs.json} "$out/"
git rev-parse HEAD > "$out/workflow-source.txt"
printf '%s\n' 'bf9e59a13b8b7be69f6fbfcb24a3838bb99b7e6565acc80972da913f6bbd6ce5  candidate.patch' '3b1082b603a5f4796fe2f499781a14152eada05c6947bc5aa0d3555dcaebc119  inputs.json' > "$out/input-manifest.sha256"
(cd "$out" && sha256sum -c input-manifest.sha256)
run_gate fetch timeout --signal=TERM --kill-after=20s 8m git fetch --depth=2 --no-tags https://github.com/tangency-labs/solidcraft.git "$pin"
git switch --detach FETCH_HEAD
test "$(git rev-parse HEAD)" = "$pin"
git update-ref refs/remotes/origin/main "$pin"
git rev-parse HEAD HEAD^{tree} > "$out/source.txt"
python3 - "$out" "$pin" <<'PY'
import hashlib, json, pathlib, subprocess, sys
out = pathlib.Path(sys.argv[1])
m = json.loads((out / 'inputs.json').read_text())
assert m['base'] == sys.argv[2]
assert len(m['files']) == len({f['path'] for f in m['files']}) == 5
assert len(m['pins']) == 18
for path, blob in m['pins'].items():
    assert subprocess.check_output(['git', 'hash-object', path], text=True).strip() == blob, path
for f in m['files']:
    p = pathlib.Path(f['path'])
    assert subprocess.check_output(['git', 'hash-object', str(p)], text=True).strip() == f['base_blob'], p
    assert hashlib.sha256(p.read_bytes()).hexdigest() == f['base_sha256'], p
(out / 'expected-paths.txt').write_text(''.join(f"{p}\n" for p in sorted(f['path'] for f in m['files'])))
print('PASS: 18 configuration blob pins and five base file SHA256/blob pairs')
PY
run_gate patch-check git apply --index --check "$out/candidate.patch"
run_gate patch-apply git apply --index "$out/candidate.patch"
run_gate diff-check git diff --cached --check
git diff --cached --name-only | sort > "$out/changed-files.txt"
diff -u "$out/expected-paths.txt" "$out/changed-files.txt"
git diff --cached --numstat > "$out/numstat.txt"
awk '{a+=$1; d+=$2; n++} END {exit !(n==5 && a==726 && d==65)}' "$out/numstat.txt"
git diff --cached --binary > "$out/applied.patch"
run_gate reverse-check git apply --index --reverse --check "$out/candidate.patch"
git -c user.name='SolidCraft isolated test' -c user.email='test@invalid.example' -c commit.gpgsign=false commit -m 'test: W23 T352 isolated validation snapshot'
test "$(git rev-parse HEAD^)" = "$pin"
git diff --check HEAD^ HEAD
git rev-parse HEAD HEAD^{tree} > "$out/candidate.txt"
git diff --name-only -z "$pin" HEAD > "$out/changed-paths.nul"
python3 - "$out" <<'PY'
import hashlib, json, pathlib, re, subprocess, sys
out = pathlib.Path(sys.argv[1])
m = json.loads((out / 'inputs.json').read_text())
paths = {f['path']: f['sha256'] for f in m['files']}
paths.update({p: hashlib.sha256(pathlib.Path(p).read_bytes()).hexdigest() for p in m['pins']})
for p, h in paths.items():
    assert hashlib.sha256(pathlib.Path(p).read_bytes()).hexdigest() == h, p
(out / 'source-sha256.txt').write_text(''.join(f'{h}  {p}\n' for p, h in sorted(paths.items())))
names = {r['name']: r['path'] for r in m['inventory']}
assert len(names) == len(m['inventory']) == 22
found = {n: [] for n in names}
pattern = re.compile(r'\bfn\s+(' + '|'.join(map(re.escape, names)) + r')\s*\(')
tracked = subprocess.check_output(['git', 'ls-files', '-z', '--', '*.rs']).decode().split('\0')
for path in filter(None, tracked):
    for match in pattern.finditer(pathlib.Path(path).read_text(encoding='utf-8')):
        found[match.group(1)].append(path)
(out / 'test-inventory.json').write_text(json.dumps(found, indent=2) + '\n')
assert all(found[n] == [p] for n, p in names.items()), found
print('PASS: five candidate SHA256 checks and 22 unique test names across tracked Rust files')
PY
rustc -Vv > "$out/rustc.txt"
cargo -V > "$out/cargo.txt"
rustfmt --version > "$out/rustfmt.txt"
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
git status --porcelain --untracked-files=no > "$out/pre-git-status.txt"
test ! -s "$out/pre-git-status.txt"
printf '%s\n' 'PASS: static source reconstruction' > "$out/preflight.txt"

# The accepted R1 tree, not the incidental synthetic commit timestamp, is the candidate identity.
test "$(git rev-parse HEAD^{tree})" = 4238ec94b20653d8edad8d0825bde8730cf60b90
printf '%s\n' 'T352-B1-R1 tree matched' > "$out/accepted-tree.txt"
fail=0
run_group() {
  local id="$1" label="$2" commands="$3" started ended rc=0
  printf '%s\n' "$label" > "$out/group-$id.name"
  printf '%s\n' "$commands" > "$out/group-$id.commands"
  started=$(date +%s)
  run_gate "group-$id" bash -e -o pipefail -c "$commands" || rc=$?
  ended=$(date +%s)
  printf '%s\t%s\t%s\t%s\n' "$id" "$rc" "$((ended-started))" "$label" >> "$out/group-summary.tsv"
  if [ "$rc" != 0 ]; then fail=1; fi
}
run_group 14 'Design format pending changes' 'bash scripts/test-format-pending.sh'
run_group 15 'Kernel result pending changes' 'bash scripts/test-result-versions-pending.sh'
run_group 16 'Web app offline use and updates (headless Chrome)' 'cargo xtask web-offline-test'
run_group 17 'Affected-package selection self-test' 'python3 -I scripts/ci/test_affected.py'
run_group 18 'Merge-of-main detection self-test' 'python3 -I scripts/ci/test_main_merge.py'
run_group 19 'SolidCore publish-list self-test' 'python3 -I scripts/ci/test_solidcore_publish.py'
run_group 20 'Drawing acceptance fixture contracts' 'if test -f tests/fixtures/w23a-drawing-updates/validate.py; then
  python3 -I tests/fixtures/w23a-drawing-updates/validate.py
fi
if test -f tests/fixtures/w23-assembly-sheet/validate.py; then
  python3 -I tests/fixtures/w23-assembly-sheet/validate.py
fi'
run_group 21 'Claim, triage and PR-check bot tests' 'node --test scripts/claim/*.test.js scripts/triage/*.test.js scripts/pr-checks/*.test.js'
# Require the actual browser test, not the upstream non-blocking warning fallback.
if ! grep -Fxq 'web-offline-test: passed' "$out/group-16.stdout.log"; then
  echo 'Browser test did not report an actual pass (official CI treats failures as warnings, #14591).' | tee "$out/browser-status.txt"
  fail=1
else
  printf '%s\n' 'PASS: actual headless Chrome offline test' > "$out/browser-status.txt"
fi
sha256sum -c "$out/source-sha256.txt" | tee "$out/final-source-check.txt"
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
test "$(git rev-parse HEAD^{tree})" = 4238ec94b20653d8edad8d0825bde8730cf60b90
test "$(wc -l < "$out/group-summary.tsv")" = 8
test "$fail" = 0
printf '%s\n' 'PASS: T352-B3 remaining eight official repository check groups, including actual browser test; functional tests pending' > "$out/result.txt"
