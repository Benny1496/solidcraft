#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t354-a"
test "$(git rev-parse HEAD^{tree})" = 2aa6ba8420f0cc35d5de4f9a0b714d785e27baa4
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
test "$E2_CACHE_HIT" = true
python3 -I - "$out" <<'PY'
import hashlib, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'e2-reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == '4f2126f81f020cbd8859302a56a9738918c2ecddbd3bf3ba8321b45568400265'
with zipfile.ZipFile(archive) as z:
    names = z.namelist()
    assert len(set(names)) == len(names)
    assert z.testzip() is None
    data = z.read('SHA256SUMS').decode().splitlines()
    for name in ('target-sha256.txt','sccache-sha256.txt','accepted-engine.sha256','foundation-sha256.txt','e1-r1-foundation-sha256.txt','source-sha256.txt','test-inventory.json'):
        member = z.read(name)
        assert f'{hashlib.sha256(member).hexdigest()}  ./{name}' in data, name
        (out / ('e2-' + name)).write_bytes(member)
archive.unlink()
PY
for spec in target sccache; do
  manifest="$out/e2-$spec-sha256.txt"
  test -s "$manifest"
  if [ "$spec" = target ]; then
    find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/e2-restored-$spec.txt"
  else
    (cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/e2-restored-$spec.txt"
  fi
  cmp "$manifest" "$out/e2-restored-$spec.txt"
done
cmp "$out/e2-source-sha256.txt" "$out/source-sha256.txt"
cmp "$out/e2-test-inventory.json" "$out/test-inventory.json"
printf '%s\n' '3fad6ac15f15e17d9d328bec7b26922b630b53a96c3c07e42ade3255d1aa7ad4  target/ci/deps/solidcraft_engine-cb05ded59e51b3d2' > "$out/accepted-engine.sha256"
cmp "$out/e2-accepted-engine.sha256" "$out/accepted-engine.sha256"
sha256sum -c "$out/accepted-engine.sha256"
sha256sum -c "$out/e2-foundation-sha256.txt"
awk 'NR==FNR { h=$1; next } $1==h && $2 ~ /^target\/ci\/deps\/libsolidcraft_engine-[0-9a-f]+\.rlib$/ {print}' \
  "$out/e2-foundation-sha256.txt" "$out/e2-target-sha256.txt" > "$out/e2-engine-stable.sha256"
test -s "$out/e2-engine-stable.sha256"
sha256sum -c "$out/e2-engine-stable.sha256"
sha256sum -c "$out/e2-e1-r1-foundation-sha256.txt"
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
  swap_file="$RUNNER_TEMP/t354-e3a.swap"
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
names = ('solidcraft-engine', 'solidcraft-kernel', 'solidcraft-doc', 'image')
def read_graph(path):
    found = {n: set() for n in names}
    for line in path.read_text().splitlines():
        line = re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]', '', line)
        if '|' not in line:
            continue
        package, raw = line.split('|', 1)
        match = re.match(r'^([A-Za-z0-9_-]+) v[0-9]', package)
        if match and match[1] in found:
            found[match[1]].add(tuple(sorted(f for f in raw.strip().removesuffix(' (*)').strip().split(',') if f)))
    assert all(len(v) == 1 for v in found.values()), found
    return {n: list(next(iter(v))) for n, v in found.items()}
g = read_graph(out / 'ui-graph.stdout.log')
required = {'bundled-render-library', 'cadir', 'mesh-convert', 'plugins', 'profile', 'test-support', 'usage-stats'}
assert required <= set(g['solidcraft-engine']) <= required | {'default', 'solidcore'}, g
assert 'solidcore' in g['solidcraft-kernel'] and 'mesh-convert' in g['solidcraft-doc'], g
assert {'png','hdr','jpeg','ico','gif','webp','bmp','tiff'} <= set(g['image']), g
features = set(g['solidcraft-engine']) | {n + '/' + f for n in names[1:] for f in g[n]}
assert all(re.fullmatch(r'[A-Za-z0-9_/-]+', f) for f in features), features
(out / 'ui-shared-features.json').write_text(json.dumps(g, indent=2) + '\n')
(out / 'engine-build-features.txt').write_text(','.join(sorted(features)) + '\n')
PYGRAPH
features="$(cat "$out/engine-build-features.txt")"
run_gate engine-graph cargo tree --color never --locked -p solidcraft-engine --target x86_64-unknown-linux-gnu --no-default-features --features "$features" -e normal,build --prefix none --format '{p}|{f}'
python3 - "$out" <<'PYGRAPH'
import json, pathlib, re, sys
out = pathlib.Path(sys.argv[1])
expected = json.loads((out / 'ui-shared-features.json').read_text())
actual = {n: set() for n in expected}
for line in (out / 'engine-graph.stdout.log').read_text().splitlines():
    line = re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]', '', line)
    if '|' not in line:
        continue
    package, raw = line.split('|', 1)
    match = re.match(r'^([A-Za-z0-9_-]+) v[0-9]', package)
    if match and match[1] in actual:
        actual[match[1]].add(tuple(sorted(f for f in raw.strip().removesuffix(' (*)').strip().split(',') if f)))
assert all(actual[n] == {tuple(v)} for n, v in expected.items()), (actual, expected)
(out / 'engine-graph-check.txt').write_text('PASS: Engine, kernel, doc and image features match native UI graph\n')
PYGRAPH
sccache --start-server
sccache --zero-stats
sccache --show-stats --stats-format json > "$out/sccache-before.json"
printf '%s\n' "cargo build --locked -p solidcraft-engine --lib --profile ci --no-default-features --features $features -v --message-format=json-render-diagnostics" > "$out/command.txt"
started=$(date +%s)
build_rc=0
run_gate build env RUSTC_WRAPPER=sccache cargo build --locked -p solidcraft-engine --lib --profile ci --no-default-features --features "$features" -v --message-format=json-render-diagnostics || build_rc=$?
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
wanted = {'solidcraft_engine'}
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
expected = set(json.loads((out / 'ui-shared-features.json').read_text())['solidcraft-engine'])
assert set(found['solidcraft_engine']['features']) == expected, found
codecs = {'jpeg', 'ico', 'gif', 'webp', 'bmp', 'tiff', 'png', 'hdr'}
image = [r for r in records if r.get('reason') == 'compiler-artifact' and r['target']['name'] == 'image' and 'lib' in r['target']['kind'] and codecs <= set(r['features'])]
assert image, 'image codec feature set missing'
(out / 'image-codec-artifacts.json').write_text(json.dumps(image, indent=2) + '\n')
(out / 'foundation-artifacts.json').write_text(json.dumps(found, indent=2)+'\n')
(out / 'foundation-sha256.txt').write_text(''.join(f"{r['sha256']}  {r['path']}\n" for r in found.values()))
print(json.dumps(found, indent=2))
PY
sha256sum -c "$out/foundation-sha256.txt"
sha256sum -c "$out/accepted-engine.sha256"
sha256sum -c "$out/e2-engine-stable.sha256"
sha256sum -c "$out/e2-e1-r1-foundation-sha256.txt"
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/sccache-sha256.txt"
test -s "$out/target-sha256.txt"
test -s "$out/sccache-sha256.txt"
du -sh target/ci "$SCCACHE_DIR" "$HOME/.cargo/registry" > "$out/cache-size.txt"
printf '%s\n' 'PASS: Engine library aligned with native UI dependency graph; earlier libraries and accepted Engine test binary checked; no function tests run' > "$out/result.txt"
