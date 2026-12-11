#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t353-d3c-r1"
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
printf '%s\n' '43e260debbfebf41b7186fad22631e777b599f4b7741cc821c35072a9e036970  source-sha256.txt' 'f22d5e4e9ced367e774ce5bc140d9e6b1235c1882fec80d011044851f3ae6369  rustc.txt' > "$out/d3b-source-reference.sha256"
(cd "$out" && sha256sum -c d3b-source-reference.sha256)
test "$(uname -m)" = x86_64
grep -Fx 'VERSION_ID="24.04"' /etc/os-release
printf '%s\n' "$SEED_CACHE_HIT" > "$out/seed-cache-hit.txt"
test "$SEED_CACHE_HIT" = true
test -d target/ci
test -d "$SCCACHE_DIR"
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/restored-target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/restored-sccache-sha256.txt"
test "$(wc -l < "$out/restored-target-sha256.txt")" = 8409
test "$(wc -l < "$out/restored-sccache-sha256.txt")" = 985
printf '%s\n' '3e16071be76e69ed30ca7bd7b02382ea8ef1f607379db46a49b3f24974d03207  restored-target-sha256.txt' 'c9f4942f4a61a6eb05be928be70eae962725bc5b8dbea9c8d989ca9da0d472e7  restored-sccache-sha256.txt' > "$out/restore-reference.sha256"
(cd "$out" && sha256sum -c restore-reference.sha256)
printf '%s\n' 'D3B same-base cache exact; 8409 target files and 985 compiler objects verified' > "$out/cache-origin.txt"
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
cat > "$out/d3b-ui-libraries-sha256.txt" <<'HASHES'
c5ab967e0153e9b25a9067a7b67fa18bbcb3b4931c63e5461280c8774b28a6e5  target/ci/deps/libsolidcraft_window_gpu-01e9eb26c5dc1310.rlib
aa589287ce28b67336447464d1baae38ba0398417106d1fa8092713bbc1d757b  target/ci/deps/libsolidcraft_viewport_gpu-da58ddfb8ec263ea.rlib
a5802932dcf329e160a73eaf689e5e239df61d9b2f901133e0405928b0d3fd1f  target/ci/deps/libsolidcraft_ui_kit-d2000c9880c591fe.rlib
HASHES
run_gate d3b-libraries-precheck sha256sum -c "$out/d3b-ui-libraries-sha256.txt"
sccache --version | tee "$out/sccache-version.txt"
grep -F '0.16.0' "$out/sccache-version.txt"
command -v cc
command -v c++
command -v pkg-config
if [ "$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo)" -lt 8388608 ]; then
  sudo fallocate -l 8G "$RUNNER_TEMP/t353-d3c-r1.swap"
  sudo chmod 600 "$RUNNER_TEMP/t353-d3c-r1.swap"
  sudo mkswap "$RUNNER_TEMP/t353-d3c-r1.swap"
  sudo swapon "$RUNNER_TEMP/t353-d3c-r1.swap"
fi
free -h > "$out/pre-build-resources.txt"
df -h >> "$out/pre-build-resources.txt"
run_gate dependencies-fetch cargo fetch --locked
run_gate ui-graph cargo tree --color never --locked -p solidcraft-ui-egui --target x86_64-unknown-linux-gnu -e normal,build,dev --prefix none --format '{p}|{f}'
printf '%s  %s\n' '73fc612c53931f400d5958e5e669f3f81b4e9189c4d889094aae26167a62681e' "$out/ui-graph.stdout.log" | sha256sum -c -
cat > "$out/dependency-wrapper.py" <<'PYWRAP'
#!/usr/bin/env python3
import json, os, pathlib, sys
args = sys.argv[1:]
names = [args[i+1] for i,x in enumerate(args[:-1]) if x == '--crate-name']
if 'solidcraft_ui_egui' in names:
    if '--test' not in args or not any(x.endswith('crates/ui-egui/src/lib.rs') for x in args):
        print('D3C unexpected UI invocation', file=sys.stderr, flush=True)
        sys.exit(87)
    out = pathlib.Path(os.environ['D3C_EVIDENCE'])
    env = {k:v for k,v in os.environ.items() if k.startswith(('CARGO_PKG_', 'CARGO_MANIFEST_', 'CARGO_BIN_EXE_')) or k in {'CARGO_CRATE_NAME','CARGO_PRIMARY_PACKAGE','CARGO_TARGET_TMPDIR','OUT_DIR','LD_LIBRARY_PATH','RUST_MIN_STACK'}}
    with (out / 'ui-root-boundary.json').open('x') as f:
        json.dump({'argv':args,'cwd':os.getcwd(),'env':env,'wrapper_exit':86}, f, indent=2)
    print('D3C_EXPECTED_UI_ROOT_BOUNDARY_86', file=sys.stderr, flush=True)
    sys.exit(86)
os.execvp('sccache', ['sccache', *args])
PYWRAP
chmod +x "$out/dependency-wrapper.py"
sccache --start-server
sccache --zero-stats
sccache --show-stats --stats-format json > "$out/sccache-before.json"
printf '%s\n' 'cargo test --locked -p solidcraft-ui-egui --lib --profile ci --no-run -v --message-format=json-render-diagnostics (wrapper stops root before rustc)' > "$out/command.txt"
started=$(date +%s)
build_rc=0
run_gate build env D3C_EVIDENCE="$out" RUSTC_WRAPPER="$out/dependency-wrapper.py" cargo test --locked -p solidcraft-ui-egui --lib --profile ci --no-run -v --message-format=json-render-diagnostics || build_rc=$?
printf '%s\n' "$(( $(date +%s) - started ))" > "$out/build-seconds.txt"
sha256sum -c "$out/source-sha256.txt" | tee "$out/final-source-check.txt"
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
test "$(git rev-parse HEAD^{tree})" = 6a54ef5c8f927c77f0ea18c388fa5bee1a562f6f
run_gate binary-postcheck sha256sum -c "$out/engine-test-program.sha256"
run_gate d1-libraries-postcheck sha256sum -c "$out/d1-ui-libraries-sha256.txt"
run_gate d2-engine-postcheck sha256sum -c "$out/d2-engine-stable.sha256"
run_gate d3a-engine-postcheck sha256sum -c "$out/d3a-r1-engine-stable.sha256"
run_gate d3b-libraries-postcheck sha256sum -c "$out/d3b-ui-libraries-sha256.txt"
run_gate ui-manifest-postcheck sha256sum -c "$out/ui-manifest-sha256.txt"
test "$build_rc" = 101
test "$(sed -n 's/^command=//p' "$out/build.exit")" = 101
test "$(sed -n 's/^stdout_tee=//p' "$out/build.exit")" = 0
test "$(sed -n 's/^stderr_tee=//p' "$out/build.exit")" = 0
python3 - "$out" <<'PYBOUND'
import hashlib, json, pathlib, re, sys
out = pathlib.Path(sys.argv[1])
root = pathlib.Path.cwd().resolve()
rows = [json.loads(l) for l in (out / 'build.stdout.log').read_text().splitlines() if l.startswith('{')]
end = [r for r in rows if r.get('reason') == 'build-finished']
assert len(end) == 1 and end[0]['success'] is False, end
marker = json.loads((out / 'ui-root-boundary.json').read_text())
args = marker['argv']
assert marker['wrapper_exit'] == 86 and '--test' in args and any(x.endswith('crates/ui-egui/src/lib.rs') for x in args)
assert pathlib.Path(marker['cwd']).resolve() == root
features = {x[9:-1] for i,x in enumerate(args) if i and args[i-1]=='--cfg' and x.startswith('feature="') and x.endswith('"')}
assert features == {'default','solidcore','usage-stats'}, features
log = re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]', '', (out / 'build.stderr.log').read_text())
assert log.splitlines().count('D3C_EXPECTED_UI_ROOT_BOUNDARY_86') == 1
errors = [l for l in log.splitlines() if re.match(r'^error(?:\[[^]]+\])?:', l)]
assert len(errors) == 1 and errors[0].startswith('error: could not compile ') and 'solidcraft-ui-egui' in errors[0], errors
assert re.search(r'exit status: 86(?:\)|\s|$)', log)
assert not any(r.get('reason')=='compiler-message' and r.get('message',{}).get('level') in {'error','failure-note'} for r in rows)
artifacts = [r for r in rows if r.get('reason')=='compiler-artifact']
assert not any(r['target']['name'].replace('-','_')=='solidcraft_ui_egui' and r.get('executable') for r in artifacts)
by_file = {pathlib.Path(f).resolve():r for r in artifacts for f in r.get('filenames',[])}
externs = [args[i+1] for i,x in enumerate(args[:-1]) if x=='--extern']
assert externs
records, hashes = {}, {}
for entry in externs:
    name, sep, raw = entry.partition('=')
    assert sep and raw and name not in records, entry
    f = pathlib.Path(raw).resolve()
    assert f.is_relative_to(root/'target/ci/deps') and f.is_file() and f.stat().st_size>0, f
    r = by_file.get(f) or by_file.get(f.with_suffix('.rmeta')) or by_file.get(f.with_suffix('.rlib'))
    assert r is not None, (name,f)
    full = f.with_suffix('.rlib') if f.suffix=='.rmeta' else f
    for p in {f,full}:
        assert p.is_file() and p.stat().st_size>0, p
        with p.open('rb') as h:
            hashes[str(p.relative_to(root))] = hashlib.file_digest(h,'sha256').hexdigest()
    records[name] = r
required = {'solidcraft_engine','solidcraft_ui_kit','solidcraft_window_gpu','solidcraft_viewport_gpu','solidcraft_control_egui','solidcraft_gpu','solidcraft_look','solidcraft_ui_text_macros','eframe','dhat','wat','egui','syn'}
assert required <= records.keys(), required-records.keys()
assert set(records['solidcraft_engine']['features']) == {'bundled-render-library','cadir','mesh-convert','plugins','profile','solidcore','test-support','usage-stats'}, records['solidcraft_engine']['features']
assert {'persistence','default_fonts','wgpu','wayland','x11'} <= set(records['eframe']['features'])
assert 'test-support' in records['solidcraft_ui_kit']['features'] and 'lock_nesting_report' in records['egui']['features'] and 'visit' in records['syn']['features']
(out / 'ui-extern-artifacts.json').write_text(json.dumps(records,indent=2)+'\n')
(out / 'ui-extern-sha256.txt').write_text(''.join(f'{v}  {p}\n' for p,v in sorted(hashes.items())))
generated = pathlib.Path(marker['env']['OUT_DIR']).resolve()
assert generated.is_relative_to(root/'target/ci/build') and generated.is_dir(), generated
files = sorted(p for p in generated.rglob('*') if p.is_file())
assert files
with (out/'ui-generated-sha256.txt').open('w') as manifest:
    for p in files:
        with p.open('rb') as h:
            manifest.write(f'{hashlib.file_digest(h,"sha256").hexdigest()}  {p.relative_to(root)}\n')
(out / 'dependency-boundary-check.txt').write_text(f'PASS: {len(records)} direct dependency inputs verified; root deliberately not compiled\n')
PYBOUND
run_gate ui-extern-check sha256sum -c "$out/ui-extern-sha256.txt"
run_gate ui-generated-check sha256sum -c "$out/ui-generated-sha256.txt"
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
run_gate final-externs sha256sum -c "$out/ui-extern-sha256.txt"
run_gate final-generated sha256sum -c "$out/ui-generated-sha256.txt"
printf '%s\n' 'PASS: T353-D3C-R1 native UI dependencies verified; deliberate root boundary; no UI executable or function tests; cache save follows' > "$out/result.txt"
