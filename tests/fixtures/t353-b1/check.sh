#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t353-b1"
mkdir -p "$out"
pin=f9317d66df514a36107da10785c8dd7bbae1b2f1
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
cp tests/fixtures/t353-b1/{candidate.patch,inputs.json} "$out/"
git rev-parse HEAD > "$out/workflow-source.txt"
printf '%s\n' '539f7cfa069e167e7e452779f8c56ba482e9c8482e229178632016e35a634936  candidate.patch' 'bc1655043d5894aa7d8bd58761f1439afec785144d8556b91f5da6f057a45733  inputs.json' > "$out/input-manifest.sha256"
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
git -c user.name='SolidCraft isolated test' -c user.email='test@invalid.example' -c commit.gpgsign=false commit -m 'test: W23 T353 isolated validation snapshot'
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
# Run both independent gates, even when formatting fails.
fmt=0
run_gate format timeout --signal=TERM --kill-after=20s 5m cargo fmt --all -- --check || fmt=$?
meta=0
run_gate metadata timeout --signal=TERM --kill-after=20s 6m cargo metadata --locked --no-deps --format-version 1 || meta=$?
scope=0
if [ "$meta" = 0 ]; then
  cp "$out/metadata.stdout.log" "$out/cargo-metadata.json"
  run_gate affected python3 -I scripts/ci/affected.py --paths "$out/changed-paths.nul" --metadata "$out/cargo-metadata.json" || scope=$?
  run_gate owners python3 -I scripts/ci/affected.py --owners --paths "$out/changed-paths.nul" --metadata "$out/cargo-metadata.json" || scope=1
  if [ "$scope" = 0 ]; then
    python3 - "$out" <<'PY'
import json, pathlib, sys
out = pathlib.Path(sys.argv[1])
def parse(name):
    return dict(line.split('=', 1) for line in (out / (name + '.stdout.log')).read_text().splitlines())
a, o = parse('affected'), parse('owners')
assert a['full'] == o['full'] == 'false', (a, o)
assert set(o['packages'].split()) == {'solidcraft-engine', 'solidcraft-ui-egui'}, o
required = {'solidcraft', 'solidcraft-cli', 'solidcraft-engine', 'solidcraft-engine-app', 'solidcraft-engine-cam', 'solidcraft-gpu', 'solidcraft-mcp', 'solidcraft-ui-egui', 'solidcraft-web'}
selected = set(a['packages'].split())
assert required <= selected, (required - selected, a)
meta = json.loads((out / 'cargo-metadata.json').read_text())
pkgs = {p['name']: p for p in meta['packages']}
assert selected <= set(pkgs)
summary = {'owners': sorted(o['packages'].split()), 'affected': sorted(selected), 'declared_targets': {p: len(pkgs[p]['targets']) for p in sorted(selected)}, 'gates': {'native': True, 'wasm': True, 'i18n': True, 'kernel_coverage_xtask': True, 'repo_checks': True}, 'scope_note': 'cold PR scope; full xtask CI and event-specific gates assessed separately'}
(out / 'scope-plan.json').write_text(json.dumps(summary, indent=2) + '\n')
print(json.dumps(summary, indent=2))
PY
  fi
fi
sha256sum -c "$out/source-sha256.txt" | tee "$out/final-source-check.txt"
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
test "$(git rev-parse HEAD^{tree})" = "$(tail -n1 "$out/candidate.txt")"
printf 'format=%s\nmetadata=%s\nscope=%s\n' "$fmt" "$meta" "$scope" > "$out/gates.exit"
test "$fmt" = 0
test "$meta" = 0
test "$scope" = 0
# Restore only validated content-addressed compiler objects as a cross-base seed.
test "$(uname -m)" = x86_64
grep -Fx 'VERSION_ID="24.04"' /etc/os-release
printf '%s\n' 'f22d5e4e9ced367e774ce5bc140d9e6b1235c1882fec80d011044851f3ae6369  rustc.txt' > "$out/seed-rustc.sha256"
(cd "$out" && sha256sum -c seed-rustc.sha256)
mkdir -p "$SCCACHE_DIR"
printf '%s\n' "$SEED_CACHE_HIT" > "$out/seed-cache-hit.txt"
if [ "$SEED_CACHE_HIT" = true ]; then
  (cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/seed-sccache-sha256.txt"
  test "$(wc -l < "$out/seed-sccache-sha256.txt")" = 74
  printf '%s\n' '0ea72be802e506ed338f9675c2670039a3cdbf5fcf28411616bbd81211b7239f  seed-sccache-sha256.txt' > "$out/seed-manifest.sha256"
  (cd "$out" && sha256sum -c seed-manifest.sha256)
  # Cache action versions include the original path list; discard old Cargo outputs before any build.
  rm -rf -- target/ci
  printf '%s\n' 'Verified C1 compiler objects; old target/ci discarded; registry/git retained' > "$out/cache-origin.txt"
else
  test -z "$(find "$SCCACHE_DIR" -type f -print -quit)"
  printf '%s\n' 'No exact seed restored; cold compiler cache' > "$out/cache-origin.txt"
fi
test ! -e target/ci
sccache --version | tee "$out/sccache-version.txt"
grep -F '0.16.0' "$out/sccache-version.txt"
command -v cc
command -v c++
command -v pkg-config
if [ "$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo)" -lt 8388608 ]; then
  sudo fallocate -l 8G "$RUNNER_TEMP/t353-b1.swap"
  sudo chmod 600 "$RUNNER_TEMP/t353-b1.swap"
  sudo mkswap "$RUNNER_TEMP/t353-b1.swap"
  sudo swapon "$RUNNER_TEMP/t353-b1.swap"
fi
free -h > "$out/pre-build-resources.txt"
df -h >> "$out/pre-build-resources.txt"
run_gate dependencies-fetch cargo fetch --locked
sccache --start-server
sccache --zero-stats
sccache --show-stats --stats-format json > "$out/sccache-before.json"
printf '%s\n' 'cargo build --locked -p solidcraft-doc -p solidcraft-io -p solidcraft-render --lib --profile ci --features solidcraft-io/cadir,solidcraft-io/dxf-legacy-baseline-tests,solidcraft-io/test-support,solidcraft-io/trust-unknown-source,solidcraft-render/test-support --message-format=json-render-diagnostics -v' > "$out/command.txt"
started=$(date +%s)
build_rc=0
run_gate build env RUSTC_WRAPPER=sccache cargo build --locked -p solidcraft-doc -p solidcraft-io -p solidcraft-render --lib --profile ci --features solidcraft-io/cadir,solidcraft-io/dxf-legacy-baseline-tests,solidcraft-io/test-support,solidcraft-io/trust-unknown-source,solidcraft-render/test-support --message-format=json-render-diagnostics -v || build_rc=$?
printf '%s\n' "$(( $(date +%s) - started ))" > "$out/build-seconds.txt"
run_gate sccache-stats sccache --show-stats --stats-format json
cp "$out/sccache-stats.stdout.log" "$out/sccache-after.json"
run_gate sccache-stop sccache --stop-server
sha256sum -c "$out/source-sha256.txt" | tee "$out/final-source-check.txt"
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
test "$(git rev-parse HEAD^{tree})" = "$(tail -n1 "$out/candidate.txt")"
test "$build_rc" = 0
python3 - "$out" <<'PY'
import hashlib, json, pathlib, sys
out = pathlib.Path(sys.argv[1])
records = [json.loads(l) for l in (out / 'build.stdout.log').read_text().splitlines() if l.startswith('{')]
finished = [r for r in records if r.get('reason') == 'build-finished']
assert len(finished) == 1 and finished[0]['success'] is True, finished
wanted = {'solidcraft_doc', 'solidcraft_io', 'solidcraft_render'}
found = {}
for r in records:
    if r.get('reason') != 'compiler-artifact' or r['target']['name'] not in wanted or 'lib' not in r['target']['kind'] or r['profile']['test']:
        continue
    name = r['target']['name']
    files = [pathlib.Path(p) for p in r['filenames'] if pathlib.Path(p).name == f'lib{name}.rlib']
    if not files:
        continue
    assert name not in found and len(files) == 1 and files[0].is_file(), files
    path = files[0].resolve().relative_to(pathlib.Path.cwd().resolve())
    with path.open('rb') as f:
        digest = hashlib.file_digest(f, 'sha256').hexdigest()
    found[name] = {'package_id':r['package_id'], 'path':str(path), 'sha256':digest, 'bytes':path.stat().st_size, 'fresh':r['fresh'], 'features':r['features']}
assert set(found) == wanted, found
(out / 'foundation-artifacts.json').write_text(json.dumps(found, indent=2)+'\n')
(out / 'foundation-sha256.txt').write_text(''.join(f"{r['sha256']}  {r['path']}\n" for r in found.values()))
print(json.dumps(found, indent=2))
PY
sha256sum -c "$out/foundation-sha256.txt"
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/sccache-sha256.txt"
test -s "$out/target-sha256.txt"
test -s "$out/sccache-sha256.txt"
du -sh target/ci "$SCCACHE_DIR" "$HOME/.cargo/registry" > "$out/cache-size.txt"
printf '%s\n' 'PASS: T353-B1 candidate, format, affected scope and document/io/render dependency build; functional tests pending; cache save follows' > "$out/result.txt"
