#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t356-a"
test "$(git rev-parse HEAD^{tree})" = bd9429c7cc063c5bb206d0f3215da4cd0da04a33
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
test "$C3_CACHE_HIT" = true
python3 -I - "$out" <<'PY'
import hashlib, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'c3-reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == 'ed6891cfcce46ce71ec8af9e9453395ab360b52c10d5d79be47a5958221c2327'
with zipfile.ZipFile(archive) as z:
    names = z.namelist()
    assert len(set(names)) == len(names)
    assert z.testzip() is None
    data = z.read('SHA256SUMS').decode().splitlines()
    for name in ('target-sha256.txt','sccache-sha256.txt','foundation-sha256.txt'):
        member = z.read(name)
        assert f'{hashlib.sha256(member).hexdigest()}  ./{name}' in data, name
        (out / ('c3-' + name)).write_bytes(member)
archive.unlink()
PY
for spec in target sccache; do
  manifest="$out/c3-$spec-sha256.txt"
  test -s "$manifest"
  if [ "$spec" = target ]; then
    find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/c3-restored-$spec.txt"
  else
    (cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/c3-restored-$spec.txt"
  fi
  cmp "$manifest" "$out/c3-restored-$spec.txt"
done
sha256sum -c "$out/c3-foundation-sha256.txt"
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
  sudo fallocate -l 8G "$RUNNER_TEMP/t356-c4.swap"
  sudo chmod 600 "$RUNNER_TEMP/t356-c4.swap"
  sudo mkswap "$RUNNER_TEMP/t356-c4.swap"
  sudo swapon "$RUNNER_TEMP/t356-c4.swap"
fi
free -h > "$out/pre-build-resources.txt"
df -h >> "$out/pre-build-resources.txt"
run_gate dependencies-fetch cargo fetch --locked
sccache --start-server
sccache --zero-stats
sccache --show-stats --stats-format json > "$out/sccache-before.json"
printf '%s\n' 'cargo test --locked -p solidcraft-engine --lib --profile ci --no-run --message-format=json-render-diagnostics -v' > "$out/command.txt"
started=$(date +%s)
build_rc=0
run_gate build env RUSTC_WRAPPER=sccache cargo test --locked -p solidcraft-engine --lib --profile ci --no-run --message-format=json-render-diagnostics -v || build_rc=$?
printf '%s\n' "$(( $(date +%s) - started ))" > "$out/build-seconds.txt"
sha256sum -c "$out/source-sha256.txt" | tee "$out/final-source-check.txt"
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
test "$(git rev-parse HEAD^{tree})" = "$(tail -n1 "$out/candidate.txt")"
test "$build_rc" = 0
python3 - "$out" <<'PY'
import hashlib, json, pathlib, sys
out = pathlib.Path(sys.argv[1])
root = pathlib.Path.cwd().resolve()
records = [json.loads(l) for l in (out / 'build.stdout.log').read_text().splitlines() if l.startswith('{')]
finished = [r for r in records if r.get('reason') == 'build-finished']
assert len(finished) == 1 and finished[0]['success'] is True, finished
matches = [r for r in records if r.get('reason') == 'compiler-artifact' and pathlib.Path(r.get('manifest_path', '')).resolve() == root / 'crates/engine/Cargo.toml' and r['target']['name'].replace('-', '_') == 'solidcraft_engine' and 'lib' in r['target']['kind'] and r['profile']['test'] is True and r.get('executable')]
assert len(matches) == 1, matches
r = matches[0]
exe = pathlib.Path(r['executable']).resolve()
assert exe.is_file() and exe.stat().st_size > 0
assert not r['fresh'], 'expected a fresh Engine test executable after C3'
rel = exe.relative_to(root)
assert rel.parts[:3] == ('target', 'ci', 'deps')
with exe.open('rb') as f:
    digest = hashlib.file_digest(f, 'sha256').hexdigest()
info = {'package_id':r['package_id'], 'path':str(rel), 'sha256':digest, 'bytes':exe.stat().st_size, 'fresh':r['fresh'], 'features':r['features'], 'target':r['target'], 'profile':r['profile']}
(out / 'engine-test-program.json').write_text(json.dumps(info, indent=2)+'\n')
(out / 'engine-test-program.sha256').write_text(f'{digest}  {rel}\n')
print(json.dumps(info, indent=2))
PY
sha256sum -c "$out/engine-test-program.sha256"
run_gate sccache-stats sccache --show-stats --stats-format json
cp "$out/sccache-stats.stdout.log" "$out/sccache-after.json"
sccache --stop-server > "$out/sccache-stop.log" 2>&1 || printf '%s\n' 'sccache shutdown did not confirm; check cache evidence' >> "$out/sccache-stop.log"
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/sccache-sha256.txt"
test -s "$out/target-sha256.txt"
test -s "$out/sccache-sha256.txt"
du -sh target/ci "$SCCACHE_DIR" "$HOME/.cargo/registry" > "$out/cache-size.txt"
printf '%s\n' 'PASS: fresh Engine test executable built and hashed; six targeted functional tests pending; cache save follows' > "$out/result.txt"
