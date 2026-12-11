#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t354-a"
test "$(git rev-parse HEAD^{tree})" = 2aa6ba8420f0cc35d5de4f9a0b714d785e27baa4
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
test "$E3A_CACHE_HIT" = true
python3 -I - "$out" <<'PY'
import hashlib, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'e3a-reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == '617dd8cee937d738d542589149cc8663ae6e7dc622289ace4ff0a4919c8f9ef5'
with zipfile.ZipFile(archive) as z:
    names = z.namelist()
    assert len(set(names)) == len(names)
    assert z.testzip() is None
    data = z.read('SHA256SUMS').decode().splitlines()
    for name in ('target-sha256.txt','sccache-sha256.txt','accepted-engine.sha256','foundation-sha256.txt','e2-e1-r1-foundation-sha256.txt','e2-engine-stable.sha256','source-sha256.txt','test-inventory.json'):
        member = z.read(name)
        assert f'{hashlib.sha256(member).hexdigest()}  ./{name}' in data, name
        (out / ('e3a-' + name)).write_bytes(member)
archive.unlink()
PY
for spec in target sccache; do
  manifest="$out/e3a-$spec-sha256.txt"
  test -s "$manifest"
  if [ "$spec" = target ]; then
    find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/e3a-restored-$spec.txt"
  else
    (cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/e3a-restored-$spec.txt"
  fi
  cmp "$manifest" "$out/e3a-restored-$spec.txt"
done
cmp "$out/e3a-source-sha256.txt" "$out/source-sha256.txt"
cmp "$out/e3a-test-inventory.json" "$out/test-inventory.json"
printf '%s\n' '3fad6ac15f15e17d9d328bec7b26922b630b53a96c3c07e42ade3255d1aa7ad4  target/ci/deps/solidcraft_engine-cb05ded59e51b3d2' > "$out/accepted-engine.sha256"
cmp "$out/e3a-accepted-engine.sha256" "$out/accepted-engine.sha256"
sha256sum -c "$out/accepted-engine.sha256"
python3 - "$out" <<'PYSTABLE'
import pathlib, re, sys
out = pathlib.Path(sys.argv[1])
target = [line.split(maxsplit=1) for line in (out / 'e3a-target-sha256.txt').read_text().splitlines()]
stable = set()
for filename in ('e3a-foundation-sha256.txt', 'e3a-e2-e1-r1-foundation-sha256.txt'):
    for line in (out / filename).read_text().splitlines():
        digest, path = line.split(maxsplit=1)
        stem = pathlib.Path(path).stem
        assert path == f'target/ci/{stem}.rlib'
        matches = [(h, p) for h, p in target if h == digest and re.fullmatch(r'target/ci/deps/' + re.escape(stem) + r'-[0-9a-f]+\.rlib', p)]
        assert matches, (filename, line)
        stable.update(matches)
for line in (out / 'e3a-e2-engine-stable.sha256').read_text().splitlines():
    h, p = line.split(maxsplit=1)
    assert [h, p] in target and re.fullmatch(r'target/ci/deps/libsolidcraft_engine-[0-9a-f]+\.rlib', p)
    stable.add((h, p))
assert len(stable) >= 5
(out / 'protected-prior-libraries.sha256').write_text(''.join(f'{h}  {p}\n' for h, p in sorted(stable)))
PYSTABLE
sha256sum -c "$out/protected-prior-libraries.sha256"
mkdir -p "$SCCACHE_DIR"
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
sccache --version | tee "$out/sccache-version.txt"
grep -F '0.16.0' "$out/sccache-version.txt"
command -v cc
command -v c++
command -v pkg-config
if [ "$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo)" -lt 8388608 ]; then
  swap_file="$RUNNER_TEMP/t354-e3b.swap"
  sudo fallocate -l 8G "$swap_file"
  sudo chmod 600 "$swap_file"
  sudo mkswap "$swap_file"
  sudo swapon "$swap_file"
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
run_gate sccache-stats sccache --show-stats --stats-format json
cp "$out/sccache-stats.stdout.log" "$out/sccache-after.json"
sccache --stop-server > "$out/sccache-stop.log" 2>&1 || printf '%s\n' 'sccache shutdown did not confirm; check cache evidence' >> "$out/sccache-stop.log"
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
wanted = {'solidcraft_window_gpu','solidcraft_viewport_gpu','solidcraft_ui_kit'}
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
assert 'test-support' in found['solidcraft_ui_kit']['features'], found
(out / 'foundation-artifacts.json').write_text(json.dumps(found, indent=2)+'\n')
(out / 'foundation-sha256.txt').write_text(''.join(f"{r['sha256']}  {r['path']}\n" for r in found.values()))
print(json.dumps(found, indent=2))
PY
sha256sum -c "$out/foundation-sha256.txt"
sha256sum -c "$out/accepted-engine.sha256"
sha256sum -c "$out/protected-prior-libraries.sha256"
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/sccache-sha256.txt"
test -s "$out/target-sha256.txt"
test -s "$out/sccache-sha256.txt"
du -sh target/ci "$SCCACHE_DIR" "$HOME/.cargo/registry" > "$out/cache-size.txt"
printf '%s\n' 'PASS: graphics libraries aligned with native UI dependency graph; earlier libraries and accepted Engine test binary checked; no function tests run' > "$out/result.txt"
