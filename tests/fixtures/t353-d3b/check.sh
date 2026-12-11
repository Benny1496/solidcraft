#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t353-d3b"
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
# Same-base exact checkpoint; verify every restored file before Cargo.
test "$(git rev-parse HEAD^{tree})" = 6a54ef5c8f927c77f0ea18c388fa5bee1a562f6f
printf '%s\n' '43e260debbfebf41b7186fad22631e777b599f4b7741cc821c35072a9e036970  source-sha256.txt' 'f22d5e4e9ced367e774ce5bc140d9e6b1235c1882fec80d011044851f3ae6369  rustc.txt' > "$out/d3a-r1-source-reference.sha256"
(cd "$out" && sha256sum -c d3a-r1-source-reference.sha256)
test "$(uname -m)" = x86_64
grep -Fx 'VERSION_ID="24.04"' /etc/os-release
printf '%s\n' "$SEED_CACHE_HIT" > "$out/seed-cache-hit.txt"
test "$SEED_CACHE_HIT" = true
test -d target/ci
test -d "$SCCACHE_DIR"
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/restored-target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/restored-sccache-sha256.txt"
test "$(wc -l < "$out/restored-target-sha256.txt")" = 7961
test "$(wc -l < "$out/restored-sccache-sha256.txt")" = 923
printf '%s\n' 'd4594f9f5102aa60b7ed57e975fe281323a9e6ad4ae31801455234b8327ef764  restored-target-sha256.txt' '1442334395255a49a93c6f965d844bc2c0275e9833f73f0a26689c3cdecb8f94  restored-sccache-sha256.txt' > "$out/restore-reference.sha256"
(cd "$out" && sha256sum -c restore-reference.sha256)
printf '%s\n' 'D3A-R1 same-base cache exact; 7961 target files and 923 compiler objects verified' > "$out/cache-origin.txt"
printf '%s\n' '06001ebb0c850831c21363f1953eeebf58add2e7f29d03b9887a69f9c338a3dd  target/ci/deps/solidcraft_engine-27a2f59b2e3f8716' > "$out/engine-test-program.sha256"
run_gate binary-precheck sha256sum -c "$out/engine-test-program.sha256"
test -x target/ci/deps/solidcraft_engine-27a2f59b2e3f8716
test "$(stat -c %s target/ci/deps/solidcraft_engine-27a2f59b2e3f8716)" = 1326575168
test "$(git hash-object vendor/egui/crates/egui/Cargo.toml)" = a16d8cf417bb2873700bbabe62737cb096eedc4d
sha256sum crates/window-gpu/Cargo.toml crates/viewport-gpu/Cargo.toml crates/ui-kit/Cargo.toml vendor/egui/crates/egui/Cargo.toml > "$out/ui-manifest-sha256.txt"
cat > "$out/d1-ui-libraries-sha256.txt" <<'HASHES'
378bb606d40bd6136db36f169942f4bb17779a3785e7b5081c8ecb60c1a934bc  target/ci/deps/libsolidcraft_window_gpu-ee557c7d64e61b1e.rlib
8f4d4c9ff5cfa613e51c6680e757a9bc3ddd1c70a2546b446c1ab5f2e359f8e9  target/ci/deps/libsolidcraft_viewport_gpu-75f569223f8825fc.rlib
d34f2295cfe5c8a4f8b7193027c480ef00bc55af84fbbcbe1db0649e71774946  target/ci/deps/libsolidcraft_ui_kit-67856330722a6c42.rlib
HASHES
run_gate d1-libraries-precheck sha256sum -c "$out/d1-ui-libraries-sha256.txt"
printf '%s\n' '5dbda652c54e0e2b12b50857fda0dbd9cb19eaa34a91db4d8733238d0b716ea2  target/ci/deps/libsolidcraft_engine-ec85911c926c488a.rlib' > "$out/d2-engine-stable.sha256"
run_gate d2-engine-precheck sha256sum -c "$out/d2-engine-stable.sha256"
printf '%s\n' '97a4eb5278e8bf1679afc718c4ca199b3375ff84822fb0bdd5b09207e0d1eed9  target/ci/deps/libsolidcraft_engine-2aedd3a9e271b51c.rlib' > "$out/d3a-r1-engine-stable.sha256"
run_gate d3a-r1-engine-precheck sha256sum -c "$out/d3a-r1-engine-stable.sha256"
sccache --version | tee "$out/sccache-version.txt"
grep -F '0.16.0' "$out/sccache-version.txt"
command -v cc
command -v c++
command -v pkg-config
if [ "$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo)" -lt 8388608 ]; then
  sudo fallocate -l 8G "$RUNNER_TEMP/t353-d3b.swap"
  sudo chmod 600 "$RUNNER_TEMP/t353-d3b.swap"
  sudo mkswap "$RUNNER_TEMP/t353-d3b.swap"
  sudo swapon "$RUNNER_TEMP/t353-d3b.swap"
fi
free -h > "$out/pre-build-resources.txt"
df -h >> "$out/pre-build-resources.txt"
run_gate dependencies-fetch cargo fetch --locked
run_gate ui-graph cargo tree --color never --locked -p solidcraft-ui-egui --target x86_64-unknown-linux-gnu -e normal,build,dev --prefix none --format '{p}|{f}'
python3 - "$out" <<'PYGRAPH'
import json, pathlib, re, sys
out = pathlib.Path(sys.argv[1])
expected = {
    'egui': 'bytemuck,default,default_fonts,lock_nesting_report,persistence,ron,serde',
    'egui-wgpu': 'capture,default,fragile-send-sync-non-atomic-wasm,macos-window-resize-jitter-fix,wayland,winit,x11',
    'wgpu': 'default,dx12,fragile-send-sync-non-atomic-wasm,gles,metal,parking_lot,std,vulkan,web,webgl,webgpu,wgpu-core,wgsl',
    'winit': 'ahash,bytemuck,memmap2,percent-encoding,rwh_06,sctk,wayland,wayland-backend,wayland-client,wayland-protocols,wayland-protocols-plasma,x11,x11-dl,x11rb',
    'egui-winit': 'accesskit,arboard,bytemuck,clipboard,links,serde,smithay-clipboard,wayland,webbrowser,x11',
    'image': 'bmp,gif,hdr,ico,jpeg,png,tiff,webp',
}
actual = {n: set() for n in expected}
for line in (out / 'ui-graph.stdout.log').read_text().splitlines():
    line = re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]', '', line)
    if '|' not in line:
        continue
    package, raw = line.split('|', 1)
    name = package.split(' v', 1)[0]
    if name in actual:
        actual[name].add(tuple(sorted(f for f in raw.strip().removesuffix(' (*)').strip().split(',') if f)))
assert all(actual[n] == {tuple(sorted(v.split(',')))} for n, v in expected.items()), (actual, expected)
(out / 'expected-graphics-features.json').write_text(json.dumps({k: sorted(v.split(',')) for k, v in expected.items()}, indent=2) + '\n')
flags = ['solidcraft-ui-kit/test-support'] + [f'{k}/{f}' for k, v in expected.items() for f in v.split(',')]
(out / 'graphics-build-features.txt').write_text(','.join(flags) + '\n')
PYGRAPH
features="$(cat "$out/graphics-build-features.txt")"
run_gate graphics-graph cargo tree --color never --locked -p solidcraft-window-gpu -p solidcraft-viewport-gpu -p solidcraft-ui-kit --target x86_64-unknown-linux-gnu --features "$features" -e normal,build --prefix none --format '{p}|{f}'
python3 - "$out" <<'PYGRAPH'
import json, pathlib, re, sys
out = pathlib.Path(sys.argv[1])
expected = json.loads((out / 'expected-graphics-features.json').read_text())
actual = {n: set() for n in expected}
for line in (out / 'graphics-graph.stdout.log').read_text().splitlines():
    line = re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]', '', line)
    if '|' not in line:
        continue
    package, raw = line.split('|', 1)
    name = package.split(' v', 1)[0]
    assert name not in {'solidcraft-engine', 'solidcraft-ui-egui'}, name
    if name in actual:
        actual[name].add(tuple(sorted(f for f in raw.strip().removesuffix(' (*)').strip().split(',') if f)))
assert all(actual[n] == {tuple(v)} for n, v in expected.items()), (actual, expected)
(out / 'graphics-graph-check.txt').write_text('PASS: six graphics feature sets match native UI graph; no Engine or UI root\n')
PYGRAPH
sccache --start-server
sccache --zero-stats
sccache --show-stats --stats-format json > "$out/sccache-before.json"
printf '%s\n' "cargo build --locked -p solidcraft-window-gpu -p solidcraft-viewport-gpu -p solidcraft-ui-kit --lib --profile ci --features $features -v --message-format=json-render-diagnostics" > "$out/command.txt"
started=$(date +%s)
build_rc=0
run_gate build env RUSTC_WRAPPER=sccache cargo build --locked -p solidcraft-window-gpu -p solidcraft-viewport-gpu -p solidcraft-ui-kit --lib --profile ci --features "$features" -v --message-format=json-render-diagnostics || build_rc=$?
printf '%s\n' "$(( $(date +%s) - started ))" > "$out/build-seconds.txt"
sha256sum -c "$out/source-sha256.txt" | tee "$out/final-source-check.txt"
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
test "$(git rev-parse HEAD^{tree})" = 6a54ef5c8f927c77f0ea18c388fa5bee1a562f6f
run_gate binary-after-build sha256sum -c "$out/engine-test-program.sha256"
run_gate d1-libraries-after-build sha256sum -c "$out/d1-ui-libraries-sha256.txt"
run_gate d2-engine-after-build sha256sum -c "$out/d2-engine-stable.sha256"
run_gate d3a-r1-engine-after-build sha256sum -c "$out/d3a-r1-engine-stable.sha256"
test "$build_rc" = 0
python3 - "$out" <<'PY'
import hashlib, json, pathlib, sys
out = pathlib.Path(sys.argv[1])
root = pathlib.Path.cwd().resolve()
rows = [json.loads(l) for l in (out / 'build.stdout.log').read_text().splitlines() if l.startswith('{')]
finished = [r for r in rows if r.get('reason') == 'build-finished']
assert len(finished) == 1 and finished[0]['success'] is True
artifacts, hashes = [], []
for package in ('window-gpu', 'viewport-gpu', 'ui-kit'):
    manifest = root / 'crates' / package / 'Cargo.toml'
    name = 'solidcraft_' + package.replace('-', '_')
    matches = [r for r in rows if r.get('reason') == 'compiler-artifact' and pathlib.Path(r.get('manifest_path', '')).resolve() == manifest and r['target']['name'].replace('-', '_') == name and 'lib' in r['target']['kind'] and r['profile']['test'] is False]
    assert len(matches) == 1, (package, len(matches))
    r = matches[0]
    assert r.get('executable') is None
    if package == 'ui-kit':
        assert 'test-support' in r['features']
    libs = [pathlib.Path(f).resolve() for f in r['filenames'] if f.endswith('.rlib')]
    metas = [pathlib.Path(f).resolve() for f in r['filenames'] if f.endswith('.rmeta')]
    assert len(libs) == len(metas) == 1, (package, libs, metas)
    stable = metas[0].with_suffix('.rlib')
    assert stable.is_relative_to(root / 'target/ci/deps') and stable.is_file() and stable.stat().st_size > 0, stable
    assert libs[0].is_file() and libs[0].is_relative_to(root / 'target/ci'), libs
    with stable.open('rb') as f:
        digest = hashlib.file_digest(f, 'sha256').hexdigest()
    with libs[0].open('rb') as f:
        assert hashlib.file_digest(f, 'sha256').hexdigest() == digest, libs
    hashes.append(f'{digest}  {stable.relative_to(root)}')
    artifacts.append(r)
assert len(artifacts) == len(set(hashes)) == 3
(out / 'd3b-ui-libraries.json').write_text(json.dumps(artifacts, indent=2) + '\n')
(out / 'd3b-ui-libraries-sha256.txt').write_text('\n'.join(hashes) + '\n')
PY
run_gate d3b-libraries-check sha256sum -c "$out/d3b-ui-libraries-sha256.txt"
run_gate d1-libraries-postcheck sha256sum -c "$out/d1-ui-libraries-sha256.txt"
run_gate ui-manifest-postcheck sha256sum -c "$out/ui-manifest-sha256.txt"
run_gate binary-postcheck sha256sum -c "$out/engine-test-program.sha256"
test -x target/ci/deps/solidcraft_engine-27a2f59b2e3f8716
# Compilation and executable/source gates above are independent of cache telemetry.
# Keep the server alive throughout the long, potentially non-cacheable final link.
# Preserve raw failures. Only a documented already-stopped server is nonfatal.
stats_rc=0
run_gate sccache-stats sccache --show-stats --stats-format json || stats_rc=$?
test "$(sed -n 's/^stdout_tee=//p' "$out/sccache-stats.exit")" = 0
test "$(sed -n 's/^stderr_tee=//p' "$out/sccache-stats.exit")" = 0
if [ "$stats_rc" = 0 ]; then
  cp "$out/sccache-stats.stdout.log" "$out/sccache-after.json"
  python3 - "$out" <<'PY'
import json, pathlib, sys
out = pathlib.Path(sys.argv[1])
stats = json.loads((out / 'sccache-after.json').read_text())['stats']
status = 'AVAILABLE' if stats['compile_requests'] > 0 else 'UNAVAILABLE_OR_NO_REQUESTS'
(out / 'cache-telemetry-status.txt').write_text(status + '\n')
PY
else
  grep -Fq 'Connection refused (os error 111)' "$out/sccache-stats.stderr.log"
  printf '%s\n' 'UNAVAILABLE: cache server already stopped; raw stats exit retained' > "$out/cache-telemetry-status.txt"
fi
stop_rc=0
run_gate sccache-stop sccache --stop-server || stop_rc=$?
test "$(sed -n 's/^stdout_tee=//p' "$out/sccache-stop.exit")" = 0
test "$(sed -n 's/^stderr_tee=//p' "$out/sccache-stop.exit")" = 0
if [ "$stop_rc" = 0 ]; then
  printf '%s\n' 'STOPPED' > "$out/cache-stop-status.txt"
else
  grep -Fq 'Connection refused (os error 111)' "$out/sccache-stop.stderr.log"
  printf '%s\n' 'ALREADY_STOPPED: connection refused; raw exit retained' > "$out/cache-stop-status.txt"
fi
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/sccache-sha256.txt"
test -s "$out/target-sha256.txt"
test -s "$out/sccache-sha256.txt"
run_gate final-preserved-libraries sha256sum -c "$out/d1-ui-libraries-sha256.txt"
run_gate final-preserved-binary sha256sum -c "$out/engine-test-program.sha256"
run_gate final-preserved-d2-engine sha256sum -c "$out/d2-engine-stable.sha256"
run_gate final-d3a-r1-engine sha256sum -c "$out/d3a-r1-engine-stable.sha256"
run_gate final-d3b-libraries sha256sum -c "$out/d3b-ui-libraries-sha256.txt"
du -sh target/ci "$SCCACHE_DIR" "$HOME/.cargo/registry" > "$out/cache-size.txt"
printf '%s\n' 'PASS: T353-D3B native UI graphics variants built and hashed; previous stable libraries and accepted Engine binary unchanged; no function tests; cache save follows' > "$out/result.txt"
