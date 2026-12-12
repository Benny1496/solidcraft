#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t355-a"
test "$(git rev-parse HEAD^{tree})" = 2d59c66742dae4b6a847937a01d14be319da2916
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
test "$E3D_CACHE_HIT" = true
python3 -I - "$out" <<'PY'
import hashlib, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'e3d-reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == '5b957e39a08985093be0fe8bce57bf9ea9c19cc2c72031aa88ded16bf45e45f8'
with zipfile.ZipFile(archive) as z:
    names = z.namelist()
    assert len(set(names)) == len(names)
    assert z.testzip() is None
    data = z.read('SHA256SUMS').decode().splitlines()
    for name in ('target-sha256.txt','sccache-sha256.txt','accepted-engine.sha256','protected-prior-libraries.sha256','ui-test-program.sha256','source-sha256.txt','test-inventory.json','test-result.txt'):
        member = z.read(name)
        assert f'{hashlib.sha256(member).hexdigest()}  ./{name}' in data, name
        (out / ('e3d-' + name)).write_bytes(member)
archive.unlink()
assert (out / 'e3d-test-result.txt').read_text() == '4/4 passed; 0 failed; 0 errors\n'
PY
for spec in target sccache; do
  manifest="$out/e3d-$spec-sha256.txt"
  test -s "$manifest"
  if [ "$spec" = target ]; then
    find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/e3d-restored-$spec.txt"
  else
    (cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/e3d-restored-$spec.txt"
  fi
  cmp "$manifest" "$out/e3d-restored-$spec.txt"
done
cmp "$out/e3d-source-sha256.txt" "$out/source-sha256.txt"
cmp "$out/e3d-test-inventory.json" "$out/test-inventory.json"
printf '%s\n' '76561c5c4ce7906232d9ce1d58522dbc6c3421ec62bdb7f43ef1ae2f88e93cc0  target/ci/deps/solidcraft_engine-cff29efed7f18bc0' > "$out/accepted-engine.sha256"
cmp "$out/e3d-accepted-engine.sha256" "$out/accepted-engine.sha256"
sha256sum -c "$out/accepted-engine.sha256"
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
resource_snapshot() {
  printf '\n[resource snapshot] %s\n' "$(date -u +%FT%TZ)"
  free -m
  df -h .
  ps -eo pid,ppid,comm,etime,pcpu,rss --sort=-rss | sed -n '1,12p'
  printf '%s\n' '[cgroup membership]'
  cat /proc/self/cgroup || true
  local cg
  cg=$(sed -n 's/^0:://p' /proc/self/cgroup)
  for f in memory.current memory.max memory.peak memory.events memory.swap.current memory.swap.max; do
    if [ -r "/sys/fs/cgroup$cg/$f" ]; then
      printf '%s\n' "[cgroup $f]"
      cat "/sys/fs/cgroup$cg/$f" || true
    fi
  done
}
git diff --name-only -z b02d007b6cd4b98b78471521d09328344f42cfa4 HEAD -- > "$out/changed-paths.nul"
test "$CARGO_BUILD_JOBS" = 1
for f in accepted-engine.sha256 ui-test-program.sha256 protected-prior-libraries.sha256; do
  run_gate "pre-$f" sha256sum -c "$out/e3d-$f"
done
run_gate metadata cargo metadata --locked --no-deps --format-version 1
cp "$out/metadata.stdout.log" "$out/cargo-metadata.json"
run_gate affected python3 -I scripts/ci/affected.py --paths "$out/changed-paths.nul" --metadata "$out/cargo-metadata.json"
run_gate owners python3 -I scripts/ci/affected.py --owners --paths "$out/changed-paths.nul" --metadata "$out/cargo-metadata.json"
grep -Fx 'full=false' "$out/affected.stdout.log"
grep -Fx 'packages=solidcraft solidcraft-cli solidcraft-engine solidcraft-engine-app solidcraft-engine-cam solidcraft-gpu solidcraft-mcp solidcraft-ui-egui solidcraft-web' "$out/affected.stdout.log"
grep -Fx 'packages=solidcraft-engine solidcraft-ui-egui' "$out/owners.stdout.log"
python3 - "$out" <<'PYSCOPE'
import json, pathlib, sys
out=pathlib.Path(sys.argv[1])
m=json.loads((out/'cargo-metadata.json').read_text())
selected={'solidcraft':3,'solidcraft-cli':9,'solidcraft-engine':12,'solidcraft-engine-app':1,'solidcraft-engine-cam':1,'solidcraft-gpu':92,'solidcraft-mcp':2,'solidcraft-ui-egui':9,'solidcraft-web':3}
actual={p['name']:len(p['targets']) for p in m['packages'] if p['name'] in selected}
assert set(actual)==set(selected) and sum(actual.values())==132, actual
(out/'selected-packages.txt').write_text(''.join(n+'\n' for n in selected))
(out/'declared-targets.json').write_text(json.dumps({p['name']:p['targets'] for p in m['packages'] if p['name'] in selected},indent=2)+'\n')
PYSCOPE
grep -F 'cargo clippy' .github/workflows/ci.yml > "$out/official-clippy-command.txt"
run_gate clippy-version cargo clippy --version
command -v cc
command -v pkg-config
if [ "$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo)" -lt 8388608 ]; then
  swap_file="$RUNNER_TEMP/t355-g.swap"
  sudo fallocate -l 8G "$swap_file"
  sudo chmod 600 "$swap_file"
  sudo mkswap "$swap_file"
  sudo swapon "$swap_file"
fi
resource_snapshot | tee "$out/pre-lint-resources.log"
sccache --start-server
sccache --zero-stats
run_gate cache-before sccache --show-stats --stats-format json
(
  while true; do
    {
      resource_snapshot
      timeout 5s sccache --show-stats --stats-format json || printf 'stats_exit=%s\n' "$?"
    } 2>&1 | tee -a "$out/clippy-resources.log"
    sleep 30
  done
) &
sampler=$!
trap 'kill "$sampler" 2>/dev/null || true' EXIT
started=$(date +%s)
clippy_rc=0
run_gate clippy timeout --signal=TERM --kill-after=20s 27m env RUSTC_WRAPPER=sccache cargo clippy -p solidcraft -p solidcraft-cli -p solidcraft-engine -p solidcraft-engine-app -p solidcraft-engine-cam -p solidcraft-gpu -p solidcraft-mcp -p solidcraft-ui-egui -p solidcraft-web --all-targets --profile ci --locked --message-format=json-render-diagnostics -- -D warnings || clippy_rc=$?
printf '%s\n' "$(( $(date +%s) - started ))" > "$out/build-seconds.txt"
printf '%s\n' "$clippy_rc" > "$out/clippy-return.txt"
kill "$sampler" 2>/dev/null || true
wait "$sampler" 2>/dev/null || true
trap - EXIT
resource_snapshot | tee "$out/post-lint-resources.log"
run_gate cache-after sccache --show-stats --stats-format json
sccache --stop-server > "$out/sccache-stop.log" 2>&1 || printf '%s\n' 'sccache shutdown did not confirm' >> "$out/sccache-stop.log"
for f in accepted-engine.sha256 ui-test-program.sha256 protected-prior-libraries.sha256; do
  run_gate "post-$f" sha256sum -c "$out/e3d-$f"
done
run_gate source-postcheck sha256sum -c "$out/source-sha256.txt"
test "$(git rev-parse HEAD^{tree})" = 2d59c66742dae4b6a847937a01d14be319da2916
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/sccache-sha256.txt"
test -s "$out/sccache-sha256.txt"
grep -Fx "command=$clippy_rc" "$out/clippy.exit"
grep -Fx 'stdout_tee=0' "$out/clippy.exit"
grep -Fx 'stderr_tee=0' "$out/clippy.exit"
if [ "$clippy_rc" = 124 ]; then
  printf '%s\n' 'PARTIAL: lint command time budget expired; no lint acceptance' > "$out/result.txt"
  printf '%s\n' 'cache_ready=true' >> "$GITHUB_OUTPUT"
  exit 124
fi
test "$clippy_rc" = 0
python3 - "$out" <<'PYLINT'
import json, pathlib, sys
out=pathlib.Path(sys.argv[1])
rows=[json.loads(l) for l in (out/'clippy.stdout.log').read_text().splitlines() if l.strip()]
end=[r for r in rows if r.get('reason')=='build-finished']
assert len(end)==1 and end[0]['success'] is True
meta=json.loads((out/'cargo-metadata.json').read_text())
selected=(out/'selected-packages.txt').read_text().splitlines()
assert selected==['solidcraft','solidcraft-cli','solidcraft-engine','solidcraft-engine-app','solidcraft-engine-cam','solidcraft-gpu','solidcraft-mcp','solidcraft-ui-egui','solidcraft-web']
packages={p['name']:p for p in meta['packages']}
ids={packages[n]['id'] for n in selected}
diagnostics=[r for r in rows if r.get('reason')=='compiler-message']
(out/'clippy-diagnostics.json').write_text(json.dumps(diagnostics,indent=2)+'\n')
assert not any(r.get('message',{}).get('level') in {'error','failure-note'} for r in diagnostics)
assert not any(r.get('package_id') in ids and r.get('message',{}).get('level')=='warning' for r in diagnostics)
result={}
for name in selected:
    p=packages[name]
    actual=[r for r in rows if r.get('reason')=='compiler-artifact' and r.get('package_id')==p['id']]
    assert actual,name
    enabled={f for r in actual for f in r.get('features',[])}
    def key(t): return (t['name'],tuple(t['kind']))
    expected={key(t) for t in p['targets'] if set(t.get('required-features',[]))<=enabled}
    seen={key(r['target']) for r in actual}
    assert expected==seen,(name,sorted(expected-seen),sorted(seen-expected))
    for t in p['targets']:
        if t.get('test') and ('bin' in t['kind'] or 'lib' in t['kind']) and key(t) in expected:
            variants=[r for r in actual if key(r['target'])==key(t)]
            assert {r['profile']['test'] for r in variants}=={True,False},(name,t['name'])
    result[name]={'declared':len(p['targets']),'enabled':len(expected),'seen':len(seen),'features':sorted(enabled),'excluded':sorted(set(key(t) for t in p['targets'])-expected),'artifacts':actual}
(out/'clippy-targets.json').write_text(json.dumps(result,indent=2)+'\n')
print('PASS: selected packages',len(result),'enabled targets',sum(r['seen'] for r in result.values()))
PYLINT
printf '%s\n' 'PASS: strict combined nine-package affected-scope Clippy; no function tests' > "$out/result.txt"
printf '%s\n' 'cache_ready=true' >> "$GITHUB_OUTPUT"
