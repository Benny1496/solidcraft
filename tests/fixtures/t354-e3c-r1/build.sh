#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t354-a"
test "$(git rev-parse HEAD^{tree})" = 2aa6ba8420f0cc35d5de4f9a0b714d785e27baa4
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
test "$E3B_CACHE_HIT" = true
python3 -I - "$out" <<'PY'
import hashlib, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'e3b-reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == '5634fc47e92a927d79d54e0fcdf2c52bad7d51ecfe6f6ac04d9dffc668f8138a'
with zipfile.ZipFile(archive) as z:
    names = z.namelist()
    assert len(set(names)) == len(names)
    assert z.testzip() is None
    data = z.read('SHA256SUMS').decode().splitlines()
    for name in ('target-sha256.txt','sccache-sha256.txt','accepted-engine.sha256','foundation-sha256.txt','protected-prior-libraries.sha256','ui-graph.stdout.log','source-sha256.txt','test-inventory.json'):
        member = z.read(name)
        assert f'{hashlib.sha256(member).hexdigest()}  ./{name}' in data, name
        (out / ('e3b-' + name)).write_bytes(member)
archive.unlink()
PY
for spec in target sccache; do
  manifest="$out/e3b-$spec-sha256.txt"
  test -s "$manifest"
  if [ "$spec" = target ]; then
    find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/e3b-restored-$spec.txt"
  else
    (cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/e3b-restored-$spec.txt"
  fi
  cmp "$manifest" "$out/e3b-restored-$spec.txt"
done
cmp "$out/e3b-source-sha256.txt" "$out/source-sha256.txt"
cmp "$out/e3b-test-inventory.json" "$out/test-inventory.json"
printf '%s\n' '3fad6ac15f15e17d9d328bec7b26922b630b53a96c3c07e42ade3255d1aa7ad4  target/ci/deps/solidcraft_engine-cb05ded59e51b3d2' > "$out/accepted-engine.sha256"
cmp "$out/e3b-accepted-engine.sha256" "$out/accepted-engine.sha256"
sha256sum -c "$out/accepted-engine.sha256"
python3 - "$out" <<'PYSTABLE'
import pathlib, re, sys
out = pathlib.Path(sys.argv[1])
target = [line.split(maxsplit=1) for line in (out / 'e3b-target-sha256.txt').read_text().splitlines()]
stable = set()
for filename in ('e3b-foundation-sha256.txt',):
    for line in (out / filename).read_text().splitlines():
        digest, path = line.split(maxsplit=1)
        stem = pathlib.Path(path).stem
        assert path == f'target/ci/{stem}.rlib'
        matches = [(h, p) for h, p in target if h == digest and re.fullmatch(r'target/ci/deps/' + re.escape(stem) + r'-[0-9a-f]+\.rlib', p)]
        assert matches, (filename, line)
        stable.update(matches)
for line in (out / 'e3b-protected-prior-libraries.sha256').read_text().splitlines():
    h, p = line.split(maxsplit=1)
    assert [h, p] in target and re.fullmatch(r'target/ci/deps/libsolidcraft_(?:engine|window_gpu|viewport_gpu|ui_kit)-[0-9a-f]+\.rlib', p)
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
  swap_file="$RUNNER_TEMP/t354-e3c-r1.swap"
  sudo fallocate -l 8G "$swap_file"
  sudo chmod 600 "$swap_file"
  sudo mkswap "$swap_file"
  sudo swapon "$swap_file"
fi
free -h > "$out/pre-build-resources.txt"
df -h >> "$out/pre-build-resources.txt"
run_gate dependencies-fetch cargo fetch --locked
run_gate ui-graph cargo tree --color never --locked -p solidcraft-ui-egui --target x86_64-unknown-linux-gnu -e normal,build,dev --prefix none --format '{p}|{f}'
cmp "$out/e3b-ui-graph.stdout.log" "$out/ui-graph.stdout.log"
cat > "$out/dependency-wrapper.py" <<'PYWRAP'
#!/usr/bin/env python3
import json, os, pathlib, sys
args = sys.argv[1:]
names = [args[i+1] for i,x in enumerate(args[:-1]) if x == '--crate-name']
if 'solidcraft_ui_egui' in names:
    if '--test' not in args or not any(x.endswith('crates/ui-egui/src/lib.rs') for x in args):
        print('E3C unexpected UI invocation', file=sys.stderr, flush=True)
        sys.exit(87)
    out = pathlib.Path(os.environ['E3C_EVIDENCE'])
    env = {k:v for k,v in os.environ.items() if k.startswith(('CARGO_PKG_', 'CARGO_MANIFEST_', 'CARGO_BIN_EXE_')) or k in {'CARGO_CRATE_NAME','CARGO_PRIMARY_PACKAGE','CARGO_TARGET_TMPDIR','OUT_DIR','LD_LIBRARY_PATH','RUST_MIN_STACK'}}
    with (out / 'ui-root-boundary.json').open('x') as f:
        json.dump({'argv':args,'cwd':os.getcwd(),'env':env,'wrapper_exit':86}, f, indent=2)
    print('E3C_EXPECTED_UI_ROOT_BOUNDARY_86', file=sys.stderr, flush=True)
    sys.exit(86)
os.execvp('sccache', ['sccache', *args])
PYWRAP
chmod +x "$out/dependency-wrapper.py"
sccache --start-server
sccache --zero-stats
sccache --show-stats --stats-format json > "$out/sccache-before.json"
printf '%s\n' 'cargo test --locked -p solidcraft-ui-egui --lib --profile ci --no-run -v --message-format=json-render-diagnostics (wrapper stops root before rustc)' > "$out/command.txt"
started=$(date +%s)
run_gate build env E3C_EVIDENCE="$out" RUSTC_WRAPPER="$out/dependency-wrapper.py" cargo test --locked -p solidcraft-ui-egui --lib --profile ci --no-run -v --message-format=json-render-diagnostics || true
# run_gate returns a gate status, not Cargo's exit code. The receipt is authoritative.
build_rc="$(sed -n 's/^command=//p' "$out/build.exit")"
printf 'Cargo raw exit: %s\n' "$build_rc"
printf '%s\n' "$(( $(date +%s) - started ))" > "$out/build-seconds.txt"
sha256sum -c "$out/source-sha256.txt" | tee "$out/final-source-check.txt"
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
test "$(git rev-parse HEAD^{tree})" = 2aa6ba8420f0cc35d5de4f9a0b714d785e27baa4
sha256sum -c "$out/accepted-engine.sha256"
sha256sum -c "$out/protected-prior-libraries.sha256"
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
assert log.splitlines().count('E3C_EXPECTED_UI_ROOT_BOUNDARY_86') == 1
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
run_gate sccache-stats sccache --show-stats --stats-format json
cp "$out/sccache-stats.stdout.log" "$out/sccache-after.json"
sccache --stop-server > "$out/sccache-stop.log" 2>&1 || printf '%s\n' 'sccache shutdown did not confirm; check cache evidence' >> "$out/sccache-stop.log"
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/sccache-sha256.txt"
test -s "$out/target-sha256.txt"
test -s "$out/sccache-sha256.txt"
du -sh target/ci "$SCCACHE_DIR" "$HOME/.cargo/registry" > "$out/cache-size.txt"
printf '%s\n' 'PASS: native UI dependency checkpoint complete; final UI test program not compiled; no function tests run' > "$out/result.txt"
