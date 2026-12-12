#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t356-a"
test "$(git rev-parse HEAD^{tree})" = bd9429c7cc063c5bb206d0f3215da4cd0da04a33
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
test "$C2_CACHE_HIT" = true
python3 -I - "$out" <<'PY'
import hashlib, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'c2-reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == '9b3cd368cf27d78bd398e3e00cbe645f7bd866d8dee5a49c23b39adf581fee37'
with zipfile.ZipFile(archive) as z:
    names = z.namelist()
    assert len(set(names)) == len(names)
    assert z.testzip() is None
    data = z.read('SHA256SUMS').decode().splitlines()
    for name in ('target-sha256.txt','sccache-sha256.txt','foundation-sha256.txt'):
        member = z.read(name)
        assert f'{hashlib.sha256(member).hexdigest()}  ./{name}' in data, name
        (out / ('c2-' + name)).write_bytes(member)
archive.unlink()
PY
for spec in target sccache; do
  manifest="$out/c2-$spec-sha256.txt"
  test -s "$manifest"
  if [ "$spec" = target ]; then
    find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/c2-restored-$spec.txt"
  else
    (cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/c2-restored-$spec.txt"
  fi
  cmp "$manifest" "$out/c2-restored-$spec.txt"
done
sha256sum -c "$out/c2-foundation-sha256.txt"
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
  sudo fallocate -l 8G "$RUNNER_TEMP/t356-c3.swap"
  sudo chmod 600 "$RUNNER_TEMP/t356-c3.swap"
  sudo mkswap "$RUNNER_TEMP/t356-c3.swap"
  sudo swapon "$RUNNER_TEMP/t356-c3.swap"
fi
free -h > "$out/pre-build-resources.txt"
df -h >> "$out/pre-build-resources.txt"
run_gate dependencies-fetch cargo fetch --locked
sccache --start-server
sccache --zero-stats
sccache --show-stats --stats-format json > "$out/sccache-before.json"
printf '%s\n' 'cargo build --locked -p solidcraft-engine -p solidcraft-engine-app --lib --profile ci --features solidcraft-doc/mesh-convert,solidcraft-io/cadir,solidcraft-io/dxf-legacy-baseline-tests,solidcraft-io/test-support,solidcraft-io/trust-unknown-source,solidcraft-render/test-support,craft-plugin/test-support,craft-plugin-wasm/test-support,solidcraft-profile/enabled,solidcraft-sketch/solver-profiling,solidcraft-sketch/test-font-gate,solidcraft-engine-app/test-support --message-format=json-render-diagnostics -v' > "$out/command.txt"
started=$(date +%s)
build_rc=0
run_gate build env RUSTC_WRAPPER=sccache cargo build --locked -p solidcraft-engine -p solidcraft-engine-app --lib --profile ci --features solidcraft-doc/mesh-convert,solidcraft-io/cadir,solidcraft-io/dxf-legacy-baseline-tests,solidcraft-io/test-support,solidcraft-io/trust-unknown-source,solidcraft-render/test-support,craft-plugin/test-support,craft-plugin-wasm/test-support,solidcraft-profile/enabled,solidcraft-sketch/solver-profiling,solidcraft-sketch/test-font-gate,solidcraft-engine-app/test-support --message-format=json-render-diagnostics -v || build_rc=$?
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
wanted = {'solidcraft_engine', 'solidcraft_engine_app'}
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
printf '%s\n' 'PASS: fresh Engine and command registration library checkpoint; no function tests run' > "$out/result.txt"
