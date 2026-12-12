#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t356-a"
pin=9ea10d1c49b77808ac478bfda6d5e1bd5aa0b207
base_tree=406f30ff6a943823ff71d568aedb4b70118c4d57
test "${1:-}" = preflight
git rev-parse HEAD > "$out/workflow-source.txt"
(cd "$out" && printf '%s\n' 'ba81986269da55fe1285e59b5b9a1a37ac4f78870ef562e9eafd4a6bb5fe2d33  candidate.patch' | sha256sum -c -)
timeout --signal=TERM --kill-after=20s 8m git fetch --depth=2 --no-tags https://github.com/tangency-labs/solidcraft.git "$pin"
git switch --detach FETCH_HEAD
test "$(git rev-parse HEAD)" = "$pin"
test "$(git rev-parse HEAD^{tree})" = "$base_tree"
git update-ref refs/remotes/origin/main "$pin"
git rev-parse HEAD HEAD^{tree} > "$out/source.txt"
git apply --index --check "$out/candidate.patch"
git apply --index "$out/candidate.patch"
git diff --cached --check
git diff --cached --name-only | LC_ALL=C sort > "$out/changed-files.txt"
git diff --cached --numstat > "$out/numstat.txt"
awk '{a+=$1; d+=$2; n++} END {exit !(n==5 && a==726 && d==65)}' "$out/numstat.txt"
python3 -I - "$out" <<'PY'
import hashlib, json, pathlib, re, sys
out = pathlib.Path(sys.argv[1])
m = json.loads((out/'inputs.json').read_text())
assert m['changed_paths'] == (out/'changed-files.txt').read_text().splitlines()
rows = m['inventory']
assert len(rows) == len({row['name'] for row in rows}) == 6
for row in rows:
    file = pathlib.Path(row['path'])
    assert row['path'] == 'crates/engine/src/cmd/drawing_dimension_tests.rs'
    assert re.fullmatch(r'w23_[a-z_]+', row['name'])
    assert len(re.findall(r'(?m)^fn ' + re.escape(row['name']) + r'\s*\(', file.read_text())) == 1
(out/'test-inventory.json').write_text(json.dumps(rows, indent=2)+'\n')
files = sorted(set(m['changed_paths']) | {'Cargo.toml','Cargo.lock','rust-toolchain.toml','.cargo/config.toml','.config/nextest.toml','.github/workflows/ci.yml','scripts/ci/affected.py'})
with (out/'source-sha256.txt').open('w') as f:
    for name in files:
        with pathlib.Path(name).open('rb') as p:
            f.write(f"{hashlib.file_digest(p, 'sha256').hexdigest()}  {name}\n")
PY
git -c user.name='SolidCraft isolated test' -c user.email='test@invalid.example' -c commit.gpgsign=false commit -m 'test: W23 T356 isolated validation snapshot'
test "$(git rev-parse HEAD^)" = "$pin"
test "$(git rev-parse HEAD^{tree})" = bd9429c7cc063c5bb206d0f3215da4cd0da04a33
git rev-parse HEAD HEAD^{tree} > "$out/candidate.txt"
git diff --name-only -z "$pin" HEAD > "$out/changed-paths.nul"
sha256sum -c "$out/source-sha256.txt"
test -z "$(git status --porcelain --untracked-files=all)"
printf '%s\n' 'PASS: fixed Main, exact test-only patch and six targeted Engine test definitions' > "$out/preflight.txt"
