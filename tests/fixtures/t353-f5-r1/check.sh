#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t353-f5-r1"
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
  # Preserve the actual command exit; a failed log sink must never count as success.
  if [ "${codes[1]}" != 0 ] || [ "$err_rc" != 0 ]; then
    return 125
  fi
  return "${codes[0]}"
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
case "${1:?mode required}" in
preflight)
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
# Compiler-only checkpoint: D3D target cache was unavailable in the first F3 run.
test "$(git rev-parse HEAD^{tree})" = 6a54ef5c8f927c77f0ea18c388fa5bee1a562f6f
printf '%s\n' '43e260debbfebf41b7186fad22631e777b599f4b7741cc821c35072a9e036970  source-sha256.txt' 'f22d5e4e9ced367e774ce5bc140d9e6b1235c1882fec80d011044851f3ae6369  rustc.txt' > "$out/source-reference.sha256"
(cd "$out" && sha256sum -c source-reference.sha256)
test "$(uname -m)" = x86_64
grep -Fx 'VERSION_ID="24.04"' /etc/os-release
printf '%s\n' "$F4_CACHE_HIT" > "$out/seed-cache-hit.txt"
test "$F4_CACHE_HIT" = true
test -d "$SCCACHE_DIR"
mkdir -p target/ci
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/restored-target-sha256.txt"
test ! -s "$out/restored-target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/f4-restored-sccache-sha256.txt"
test "$(wc -l < "$out/f4-restored-sccache-sha256.txt")" = 1985
printf '%s\n' 'dfc2200fe412af0ee56bba53b5ad2c403f9e6b46e959411e3399668fa0cf3551  f4-restored-sccache-sha256.txt' > "$out/f4-cache-reference.sha256"
(cd "$out" && sha256sum -c f4-cache-reference.sha256)
test "$(git hash-object vendor/egui/crates/egui/Cargo.toml)" = a16d8cf417bb2873700bbabe62737cb096eedc4d
sha256sum crates/window-gpu/Cargo.toml crates/viewport-gpu/Cargo.toml crates/ui-kit/Cargo.toml vendor/egui/crates/egui/Cargo.toml > "$out/ui-manifest-sha256.txt"
python3 - "$out" <<'PYREF'
import hashlib, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out/'reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f,'sha256').hexdigest() == 'aa64cf34bb0bb11a2f4326a9cd941bfccef19de50b5f0ebe863153a246a10b4c'
with zipfile.ZipFile(archive) as z:
    assert z.testzip() is None
    pairs = [l.split('  ',1) for l in z.read('SHA256SUMS').decode().splitlines()]
    manifest = {p.removeprefix('./'):h for h,p in pairs}
    names = z.namelist()
    assert len(pairs)==len(manifest)==113 and len(names)==len(set(names))==114
    assert set(manifest)==set(names)-{'SHA256SUMS'}
    assert all(hashlib.sha256(z.read(p)).hexdigest()==h for p,h in manifest.items())
    for name in ('source.txt','source-sha256.txt','candidate.patch','inputs.json','test-inventory.json','rustc.txt','ui-manifest-sha256.txt'):
        assert (out/name).read_bytes()==z.read(name), name
    assert (out/'f4-restored-sccache-sha256.txt').read_bytes()==z.read('final-sccache-sha256.txt')
    assert z.read('result.txt')==b'PASS: T353-F4 strict app/web Clippy; combined nine-package acceptance pending; no function tests\n'
    prior=out/'historical-evidence'; prior.mkdir()
    for name in z.namelist():
        if name.startswith('historical-evidence/'):
            assert pathlib.PurePosixPath(name).parent.as_posix()=='historical-evidence'
            (prior/pathlib.PurePosixPath(name).name).write_bytes(z.read(name))
    (prior/'f4-final-sccache-sha256.txt').write_bytes(z.read('final-sccache-sha256.txt'))
    (prior/'f4-result.txt').write_bytes(z.read('result.txt'))
    def manifest(name):
        pairs=[l.split('  ',1) for l in z.read(name).decode().splitlines()]
        result={p:h for h,p in pairs}
        assert len(result)==len(pairs)
        return result
    d3d,f1,f2,f3,f4=(manifest(n) for n in ('historical-evidence/restored-sccache-sha256.txt','historical-evidence/f1-restored-sccache-sha256.txt','historical-evidence/final-sccache-sha256.txt','f3-restored-sccache-sha256.txt','final-sccache-sha256.txt'))
    assert (len(d3d),len(f1),len(f2),len(f3),len(f4))==(1239,1634,1911,1923,1985)
    assert f3==manifest('historical-evidence/f3-r1-final-sccache-sha256.txt')
    assert all(f4.get(p)==v for p,v in f3.items()) and all(f3.get(p)==v for p,v in f2.items()) and all(f2.get(p)==v for p,v in f1.items()) and all(f1.get(p)==v for p,v in d3d.items())
archive.unlink()
print('PASS: F4 archive, same source and exact compiler checkpoint; old binary manifests are historical only')
PYREF
printf '%s\n' 'D3D target cache unavailable; no old binary files restored or rehashed in this run; historical evidence retained; no functional tests' > "$out/cache-origin.txt"
# Native build prerequisites; no graphical test execution is needed for Clippy.
packages=(mesa-vulkan-drivers libvulkan1 libgl1-mesa-dri libglx-mesa0 libegl-mesa0 libgl1 libegl1 mesa-utils vulkan-tools xvfb xauth zstd libxkbcommon-x11-0)
missing=()
for p in "${packages[@]}"; do
  if ! dpkg-query -W -f='${Status}\n' "$p" 2>/dev/null | grep -qx 'install ok installed'; then missing+=("$p"); fi
done
if [ "${#missing[@]}" -gt 0 ]; then
  run_gate apt-update sudo timeout --kill-after=10s 120s apt-get update
  run_gate apt-install sudo timeout --kill-after=10s 120s apt-get install -y --no-install-recommends "${missing[@]}"
fi
dpkg-query -W -f='${Package} ${Version} ${Status}\n' "${packages[@]}" > "$out/packages.txt"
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
assert actual==selected,actual
(out/'selected-packages.txt').write_text(''.join(n+'\n' for n in selected))
(out/'declared-targets.json').write_text(json.dumps({p['name']:p['targets'] for p in m['packages'] if p['name'] in selected},indent=2)+'\n')
PYSCOPE
test "$(git hash-object .github/workflows/ci.yml)" = af8cd70979a92ff6df6a7760393ac3e12872c530
grep -F 'cargo clippy' .github/workflows/ci.yml > "$out/official-clippy-command.txt"
run_gate clippy-version cargo clippy --version
sccache --version | tee "$out/sccache-version.txt"
grep -F '0.16.0' "$out/sccache-version.txt"
printf '%s\n' 'cargo clippy -p solidcraft -p solidcraft-cli -p solidcraft-engine -p solidcraft-engine-app -p solidcraft-engine-cam -p solidcraft-gpu -p solidcraft-mcp -p solidcraft-ui-egui -p solidcraft-web --all-targets --profile ci --locked --message-format=json-render-diagnostics -- -D warnings' > "$out/command.txt"
test "$CARGO_BUILD_JOBS" = 1
printf '%s\n' '20m TERM, 20s KILL grace; timeout is not acceptance' 'CARGO_BUILD_JOBS=1 (serial scheduling only; strict scope and flags unchanged)' > "$out/time-budget.txt"
resource_snapshot | tee "$out/pre-lint-resources.log"
printf '%s\n' 'PASS: F5-R1 preflight, exact source and F4 compiler checkpoint, all nine affected packages / 132 declared targets' > "$out/preflight-result.txt"
;;
lint)
test -s "$out/preflight-result.txt"
test -s "$out/f4-restored-sccache-sha256.txt"
test "$CARGO_BUILD_JOBS" = 1
test "$(git rev-parse HEAD^{tree})" = 6a54ef5c8f927c77f0ea18c388fa5bee1a562f6f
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
run_gate clippy timeout --signal=TERM --kill-after=20s 20m env RUSTC_WRAPPER=sccache cargo clippy -p solidcraft -p solidcraft-cli -p solidcraft-engine -p solidcraft-engine-app -p solidcraft-engine-cam -p solidcraft-gpu -p solidcraft-mcp -p solidcraft-ui-egui -p solidcraft-web --all-targets --profile ci --locked --message-format=json-render-diagnostics -- -D warnings || clippy_rc=$?
printf '%s\n' "$(( $(date +%s) - started ))" > "$out/build-seconds.txt"
printf '%s\n' "$clippy_rc" > "$out/clippy-return.txt"
kill "$sampler" 2>/dev/null || true
wait "$sampler" 2>/dev/null || true
trap - EXIT
exit "$clippy_rc"
;;
integrity)
test -s "$out/preflight-result.txt"
test -s "$out/clippy-return.txt"
for manifest in source-sha256.txt ui-manifest-sha256.txt; do
  run_gate "post-$manifest" sha256sum -c "$out/$manifest"
done
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
test "$(git rev-parse HEAD^{tree})" = 6a54ef5c8f927c77f0ea18c388fa5bee1a562f6f
resource_snapshot | tee "$out/post-lint-resources.log"
run_gate cache-after timeout 15s sccache --show-stats --stats-format json
run_gate cache-stop timeout 30s sccache --stop-server
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/final-target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/final-sccache-sha256.txt"
python3 - "$out" <<'PYCACHE'
import json, pathlib, sys
out=pathlib.Path(sys.argv[1])
def manifest(name):
    pairs=[l.split('  ',1) for l in (out/name).read_text().splitlines()]
    result={p:h for h,p in pairs}
    assert len(result)==len(pairs)
    return result
old=manifest('restored-target-sha256.txt'); new=manifest('final-target-sha256.txt')
prior=manifest('f4-restored-sccache-sha256.txt'); current=manifest('final-sccache-sha256.txt')
assert len(prior)==1985 and all(current.get(p)==v for p,v in prior.items()), 'prior compiler cache changed'
stats=json.loads((out/'cache-after.stdout.log').read_text())['stats']
assert stats['cache_read_errors']==stats['cache_write_errors']==stats['cache_timeouts']==0
assert not any(stats['cache_errors']['counts'].values())
(out/'cache-delta.json').write_text(json.dumps({'target_added':len(new.keys()-old.keys()),'target_removed':len(old.keys()-new.keys()),'target_changed':sum(new[p]!=old[p] for p in old.keys()&new.keys()),'compiler_added':len(current.keys()-prior.keys()),'compiler_retained':len(prior)},indent=2)+'\n')
PYCACHE
rc=$(cat "$out/clippy-return.txt")
grep -Fx "command=$rc" "$out/clippy.exit"
grep -Fx 'stdout_tee=0' "$out/clippy.exit"
grep -Fx 'stderr_tee=0' "$out/clippy.exit"
printf '%s\n' 'PASS: source and configuration unchanged; compiler cache stopped and inventoried; historical binaries not restored' > "$out/integrity-result.txt"
case "$rc" in
  0) printf 'ready=true\ntimed_out=false\n' >> "$GITHUB_OUTPUT" ;;
  124) printf 'ready=true\ntimed_out=true\n' >> "$GITHUB_OUTPUT"; printf '%s\n' 'PARTIAL: timeout; compiler cache only, no lint acceptance' > "$out/result.txt" ;;
  *) printf 'ready=false\ntimed_out=false\n' >> "$GITHUB_OUTPUT" ;;
esac
;;
acceptance)
test "$(cat "$out/clippy-return.txt")" = 0
test -s "$out/integrity-result.txt"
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
printf '%s\n' 'PASS: T353-F5-R1 strict combined nine-package affected-scope Clippy; no function tests' > "$out/result.txt"
;;
*) exit 2 ;;
esac
