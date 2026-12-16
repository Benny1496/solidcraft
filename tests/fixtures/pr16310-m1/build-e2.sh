#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/pr16310-m1"
cd "$RUNNER_TEMP/pr16310-source"
main=76441fa1f66087b3757a432401cbba0636aa45bd
tree=bb7a2f70b68d31fa80494e75ffe577dc01a4827d
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
[[ "$(git merge-base HEAD origin/main)" == "$main" ]]
[[ -z "$(git status --porcelain --untracked-files=all)" ]]
[[ "$CACHE_HIT" == true ]]
[[ "$(rustc --version | cut -d' ' -f2)" == 1.99.1 ]]
python3 -I - "$out" <<'PY'
import hashlib, json, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'm2e1.zip'
digest = hashlib.sha256(archive.read_bytes()).hexdigest()
assert digest == '58f13c22af3eb68fb1bf5c7a1f44d2475d85ef6e003c40df9f88b1c53ef85400'
with zipfile.ZipFile(archive) as z:
    assert z.testzip() is None
    names = [n for n in z.namelist() if not n.endswith('/')]
    assert len(names) == len(set(names))
    hashes = {}
    for line in z.read('SHA256SUMS').decode().splitlines():
        h, name = line.split('  ', 1)
        name = name.removeprefix('./')
        assert name not in hashes and name in names
        assert hashlib.sha256(z.read(name)).hexdigest() == h, name
        hashes[name] = h
    assert set(hashes) == set(names) - {'SHA256SUMS'}
    assert z.read('control-commit.txt').decode().strip() == '979f757eddd90b6650af8b8dd37a63f8d8125738'
    p = json.loads(z.read('preflight.json'))
    assert p['tree'] == 'bb7a2f70b68d31fa80494e75ffe577dc01a4827d'
    assert p['parents'] == ['fe58b00c7247201a77b23272ffff9777ecf7627d', '76441fa1f66087b3757a432401cbba0636aa45bd']
    assert z.read('m2e1-result.txt').decode().startswith('PASS:')
    assert 'cargo=0' in z.read('build.exit').decode().splitlines()
    for name in ('target-sha256.txt', 'library-sha256.txt', 'rustc-build.txt', 'build-inputs.sha256'):
        (out / ('seed-' + name)).write_bytes(z.read(name))
    report = {'entries':len(names), 'verified':len(hashes), 'sha256':digest}
    (out / 'seed-archive-verification.json').write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps(report))
PY
rustc -Vv > "$out/rustc-build.txt"
cargo -V > "$out/cargo-build.txt"
cmp "$out/seed-rustc-build.txt" "$out/rustc-build.txt"
sha256sum -c "$out/seed-build-inputs.sha256" > "$out/seed-inputs-check.log"
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/restored-target-sha256.txt"
cmp "$out/seed-target-sha256.txt" "$out/restored-target-sha256.txt"
sha256sum -c "$out/seed-library-sha256.txt" > "$out/seed-library-check.log"
printf '%s\n' 'PASS: M2-E1 archive, full restored target and three graphics libraries' | tee "$out/seed-result.txt"
sha256sum Cargo.toml Cargo.lock crates/ui-egui/Cargo.toml crates/engine/Cargo.toml crates/engine-app/Cargo.toml crates/ui-kit/Cargo.toml > "$out/build-inputs.sha256"
free -h > "$out/build-resources-before.txt"
df -h >> "$out/build-resources-before.txt"
export CARGO_BUILD_JOBS=4 CARGO_INCREMENTAL=0
export CARGO_LOG=cargo::core::compiler::fingerprint=info
cargo tree --locked -p solidcraft-ui-egui --target x86_64-unknown-linux-gnu -e normal,build,dev --prefix none --format '{p}|{f}' > "$out/ui-graph.stdout.log" 2> "$out/ui-graph.stderr.log"
cat > "$out/dependency-wrapper.py" <<'PYWRAP'
#!/usr/bin/env python3
import json, os, pathlib, sys
args = sys.argv[1:]
names = [args[i+1] for i,x in enumerate(args[:-1]) if x == '--crate-name']
if 'solidcraft_ui_egui' in names:
    if '--test' not in args or not any(x.endswith('crates/ui-egui/src/lib.rs') for x in args):
        sys.exit(87)
    out = pathlib.Path(os.environ['BOUNDARY_EVIDENCE'])
    with (out / 'ui-root-boundary.json').open('x') as f:
        json.dump({'argv':args,'cwd':os.getcwd(),'out_dir':os.environ['OUT_DIR'],'wrapper_exit':86}, f, indent=2)
    print('M2E2_EXPECTED_UI_ROOT_BOUNDARY_86', file=sys.stderr, flush=True)
    sys.exit(86)
os.execvp(args[0],args)
PYWRAP
chmod +x "$out/dependency-wrapper.py"
start=$SECONDS
rc=0
BOUNDARY_EVIDENCE="$out" RUSTC_WRAPPER="$out/dependency-wrapper.py" timeout --signal=TERM --kill-after=20s 40m cargo test --locked -p solidcraft-ui-egui --lib --profile ci --no-run -v --message-format=json-render-diagnostics > "$out/build.stdout.jsonl" 2> "$out/build.stderr.log" || rc=$?
printf 'cargo=%s\nseconds=%s\n' "$rc" "$((SECONDS-start))" > "$out/build.exit"
cat "$out/build.exit"
tail -n 40 "$out/build.stderr.log"
[[ "$rc" == 101 ]]
python3 -I - "$out" <<'PY'
import hashlib,json,pathlib,re,sys
out=pathlib.Path(sys.argv[1]); root=pathlib.Path.cwd().resolve()
rows=[json.loads(line) for line in (out/'build.stdout.jsonl').open() if line.startswith('{')]
assert [r['success'] for r in rows if r.get('reason')=='build-finished']==[False]
m=json.loads((out/'ui-root-boundary.json').read_text()); args=m['argv']
assert m['wrapper_exit']==86 and '--test' in args and pathlib.Path(m['cwd']).resolve()==root
features={x[9:-1] for i,x in enumerate(args) if i and args[i-1]=='--cfg' and x.startswith('feature="') and x.endswith('"')}
assert features=={'default','solidcore','usage-stats','mesh-convert','cadir'},features
log=re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]','',(out/'build.stderr.log').read_text())
assert log.splitlines().count('M2E2_EXPECTED_UI_ROOT_BOUNDARY_86')==1
errors=[l for l in log.splitlines() if re.match(r'^error(?:\[[^]]+\])?:',l)]
assert len(errors)==1 and errors[0].startswith('error: could not compile ') and 'solidcraft-ui-egui' in errors[0],errors
assert re.search(r'exit status: 86(?:\)|\s|$)',log)
assert not any(r.get('reason')=='compiler-message' and r.get('message',{}).get('level') in {'error','failure-note'} for r in rows)
a=[r for r in rows if r.get('reason')=='compiler-artifact']
assert not any(r['target']['name']=='solidcraft_ui_egui' and r.get('executable') for r in a)
byfile={pathlib.Path(f).resolve():r for r in a for f in r.get('filenames',[])}
records={}; hashes={}
for i,arg in enumerate(args[:-1]):
    if arg!='--extern': continue
    name,sep,raw=args[i+1].partition('='); assert sep and name not in records
    f=pathlib.Path(raw).resolve(); assert f.is_relative_to(root/'target/ci/deps') and f.is_file() and f.stat().st_size>0,f
    r=byfile.get(f) or byfile.get(f.with_suffix('.rmeta')) or byfile.get(f.with_suffix('.rlib')); assert r is not None,(name,f)
    full=f.with_suffix('.rlib') if f.suffix=='.rmeta' else f
    for p in {f,full}:
        assert p.is_file() and p.stat().st_size>0,p
        with p.open('rb') as h: hashes[str(p.relative_to(root))]=hashlib.file_digest(h,'sha256').hexdigest()
    records[name]=r
required={'solidcraft_engine','solidcraft_engine_app','solidcraft_ui_kit','solidcraft_window_gpu','solidcraft_viewport_gpu','solidcraft_control_egui','solidcraft_gpu','solidcraft_look','solidcraft_ui_text_macros','eframe','dhat','wat','egui','syn'}
assert required<=records.keys(),required-records.keys()
for name,fs in {'solidcraft_engine':{'bundled-render-library','cadir','mesh-convert','plugins','profile','solidcore','test-support','usage-stats'},'solidcraft_engine_app':{'solidcore','test-support'},'eframe':{'persistence','default_fonts','wgpu','wayland','x11'},'solidcraft_ui_kit':{'test-support'},'egui':{'lock_nesting_report'},'syn':{'visit'}}.items():
    assert fs<=set(records[name]['features']),(name,records[name]['features'])
(out/'ui-extern-artifacts.json').write_text(json.dumps(records,indent=2)+'\n')
(out/'ui-extern-sha256.txt').write_text(''.join(f'{v}  {p}\n' for p,v in sorted(hashes.items())))
generated=pathlib.Path(m['out_dir']).resolve(); assert generated.is_relative_to(root/'target/ci/build') and generated.is_dir()
files=sorted(p for p in generated.rglob('*') if p.is_file()); assert files
with (out/'ui-generated-sha256.txt').open('w') as manifest:
    for p in files:
        with p.open('rb') as h: manifest.write(f'{hashlib.file_digest(h,"sha256").hexdigest()}  {p.relative_to(root)}\n')
report={'direct_dependencies':len(records),'fresh_reused':sum(r['fresh'] for r in a),'compiled':sum(not r['fresh'] for r in a),'root_features':sorted(features)}
(out/'cargo-reuse.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report))
PY
sha256sum -c "$out/ui-extern-sha256.txt" > "$out/ui-extern-check.log"
sha256sum -c "$out/ui-generated-sha256.txt" > "$out/ui-generated-check.log"
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/target-sha256.txt"
sha256sum -c "$out/build-inputs.sha256" > "$out/build-inputs-final.log"
[[ -z "$(git status --porcelain --untracked-files=all)" ]]
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
git diff --exit-code HEAD
free -h > "$out/build-resources-after.txt"
df -h >> "$out/build-resources-after.txt"
printf '%s\n' 'PASS: actual native UI dependency boundary verified; root deliberately not compiled; no functional tests' > "$out/m2e2-result.txt"
