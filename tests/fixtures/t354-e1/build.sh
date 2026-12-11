#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t354-a"
test "$(git rev-parse HEAD^{tree})" = 2aa6ba8420f0cc35d5de4f9a0b714d785e27baa4
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
test "$C4_CACHE_HIT" = true
python3 -I - "$out" <<'PY'
import hashlib, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'c4-reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == 'f1efcae979241789b4e98cb70e3610cc3e2302112e27e2a25d4670e624e8deb6'
with zipfile.ZipFile(archive) as z:
    names = z.namelist()
    assert len(set(names)) == len(names)
    assert z.testzip() is None
    data = z.read('SHA256SUMS').decode().splitlines()
    for name in ('target-sha256.txt','sccache-sha256.txt','engine-test-program.sha256','source-sha256.txt','test-inventory.json'):
        member = z.read(name)
        assert f'{hashlib.sha256(member).hexdigest()}  ./{name}' in data, name
        (out / ('c4-' + name)).write_bytes(member)
archive.unlink()
PY
for spec in target sccache; do
  manifest="$out/c4-$spec-sha256.txt"
  test -s "$manifest"
  if [ "$spec" = target ]; then
    find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/c4-restored-$spec.txt"
  else
    (cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/c4-restored-$spec.txt"
  fi
  cmp "$manifest" "$out/c4-restored-$spec.txt"
done
cmp "$out/c4-source-sha256.txt" "$out/source-sha256.txt"
cmp "$out/c4-test-inventory.json" "$out/test-inventory.json"
printf '%s\n' '3fad6ac15f15e17d9d328bec7b26922b630b53a96c3c07e42ade3255d1aa7ad4  target/ci/deps/solidcraft_engine-cb05ded59e51b3d2' > "$out/accepted-engine.sha256"
cmp "$out/c4-engine-test-program.sha256" "$out/accepted-engine.sha256"
sha256sum -c "$out/accepted-engine.sha256"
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
  sudo fallocate -l 8G "$RUNNER_TEMP/t354-e1.swap"
  sudo chmod 600 "$RUNNER_TEMP/t354-c3.swap"
  sudo mkswap "$RUNNER_TEMP/t354-c3.swap"
  sudo swapon "$RUNNER_TEMP/t354-c3.swap"
fi
free -h > "$out/pre-build-resources.txt"
df -h >> "$out/pre-build-resources.txt"
run_gate dependencies-fetch cargo fetch --locked
sccache --start-server
sccache --zero-stats
sccache --show-stats --stats-format json > "$out/sccache-before.json"
printf '%s\n' 'cargo build --locked -p solidcraft-window-gpu -p solidcraft-viewport-gpu -p solidcraft-ui-kit --lib --profile ci --features solidcraft-ui-kit/test-support,egui/lock_nesting_report -v --message-format=json-render-diagnostics' > "$out/command.txt"
started=$(date +%s)
build_rc=0
run_gate build env RUSTC_WRAPPER=sccache cargo build --locked -p solidcraft-window-gpu -p solidcraft-viewport-gpu -p solidcraft-ui-kit --lib --profile ci --features solidcraft-ui-kit/test-support,egui/lock_nesting_report -v --message-format=json-render-diagnostics || build_rc=$?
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
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/sccache-sha256.txt"
test -s "$out/target-sha256.txt"
test -s "$out/sccache-sha256.txt"
du -sh target/ci "$SCCACHE_DIR" "$HOME/.cargo/registry" > "$out/cache-size.txt"
printf '%s\n' 'PASS: fresh UI graphics and UI-kit library checkpoint, accepted Engine binary unchanged; no function tests run' > "$out/result.txt"
