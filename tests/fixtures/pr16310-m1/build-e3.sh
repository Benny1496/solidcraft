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
import hashlib,json,pathlib,sys,zipfile
out=pathlib.Path(sys.argv[1]); archive=out/'m2e2.zip'
digest=hashlib.sha256(archive.read_bytes()).hexdigest()
assert digest=='3106b90b1ed4ca8ec5fbcaee0d1de2e51077d66eaaee01c0ad653790cbe864b5'
with zipfile.ZipFile(archive) as z:
    assert z.testzip() is None
    names=[n for n in z.namelist() if not n.endswith('/')]; assert len(names)==len(set(names))
    hashes={}
    for line in z.read('SHA256SUMS').decode().splitlines():
        h,name=line.split('  ',1); name=name.removeprefix('./')
        assert name not in hashes and name in names
        assert hashlib.sha256(z.read(name)).hexdigest()==h,name
        hashes[name]=h
    assert set(hashes)==set(names)-{'SHA256SUMS'}
    assert z.read('control-commit.txt').decode().strip()=='5bee16dffd0a60bc35fbcd1538272e68976f5679'
    p=json.loads(z.read('preflight.json'))
    assert p['tree']=='bb7a2f70b68d31fa80494e75ffe577dc01a4827d'
    assert p['parents']==['fe58b00c7247201a77b23272ffff9777ecf7627d','76441fa1f66087b3757a432401cbba0636aa45bd']
    assert z.read('m2e2-result.txt').decode().startswith('PASS:')
    assert 'cargo=101' in z.read('build.exit').decode().splitlines()
    assert json.loads(z.read('cargo-reuse.json'))['direct_dependencies']==56
    for n in ('target-sha256.txt','rustc-build.txt','build-inputs.sha256','ui-root-boundary.json','ui-extern-sha256.txt','ui-generated-sha256.txt','ui-graph.stdout.log','ui-extern-artifacts.json'):
        (out/('seed-'+n)).write_bytes(z.read(n))
    report={'entries':len(names),'verified':len(hashes),'sha256':digest}
    (out/'seed-archive-verification.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report))
PY
rustc -Vv > "$out/rustc-build.txt"
cargo -V > "$out/cargo-build.txt"
cmp "$out/seed-rustc-build.txt" "$out/rustc-build.txt"
sha256sum -c "$out/seed-build-inputs.sha256" > "$out/seed-inputs-check.log"
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/restored-target-sha256.txt"
cmp "$out/seed-target-sha256.txt" "$out/restored-target-sha256.txt"
sha256sum -c "$out/seed-ui-extern-sha256.txt" > "$out/seed-extern-check.log"
sha256sum -c "$out/seed-ui-generated-sha256.txt" > "$out/seed-generated-check.log"
printf '%s\n' 'PASS: M2-E2 archive, full restored target, direct libraries and generated files' | tee "$out/seed-result.txt"
cp "$out/seed-build-inputs.sha256" "$out/build-inputs.sha256"
free -h > "$out/build-resources-before.txt"
df -h >> "$out/build-resources-before.txt"
export CARGO_BUILD_JOBS=4 CARGO_INCREMENTAL=0
export CARGO_LOG=cargo::core::compiler::fingerprint=info
cargo tree --locked -p solidcraft-ui-egui --target x86_64-unknown-linux-gnu -e normal,build,dev --prefix none --format '{p}|{f}' > "$out/ui-graph.stdout.log" 2> "$out/ui-graph.stderr.log"
cmp "$out/seed-ui-graph.stdout.log" "$out/ui-graph.stdout.log"
cat > "$out/dependency-wrapper.py" <<'PYWRAP'
#!/usr/bin/env python3
import hashlib,json,os,pathlib,sys
args=sys.argv[1:]; names=[args[i+1] for i,x in enumerate(args[:-1]) if x=='--crate-name']
if 'solidcraft_ui_egui' in names:
    out=pathlib.Path(os.environ['BOUNDARY_EVIDENCE']); root=pathlib.Path.cwd().resolve()
    prior=json.loads((out/'seed-ui-root-boundary.json').read_text())
    assert prior['wrapper_exit']==86 and pathlib.Path(prior['cwd']).resolve()==root
    assert args==prior['argv'], 'UI compiler argv differs from accepted boundary'
    assert '--test' in args and any(x.endswith('crates/ui-egui/src/lib.rs') for x in args)
    assert os.environ['OUT_DIR']==prior['out_dir']
    records={}; hashes={}
    for i,x in enumerate(args[:-1]):
        if x!='--extern':continue
        name,sep,raw=args[i+1].partition('='); assert sep and name not in records
        f=pathlib.Path(raw).resolve(); assert f.is_relative_to(root/'target/ci/deps') and f.is_file() and f.stat().st_size>0
        full=f.with_suffix('.rlib') if f.suffix=='.rmeta' else f
        records[name]=str(f)
        for p in {f,full}:
            assert p.is_file() and p.stat().st_size>0
            with p.open('rb') as h:hashes[str(p.relative_to(root))]=hashlib.file_digest(h,'sha256').hexdigest()
    assert len(records)==56
    (out/'ui-extern-sha256.txt').write_text(''.join(f'{v}  {p}\n' for p,v in sorted(hashes.items())))
    generated=pathlib.Path(os.environ['OUT_DIR']).resolve();assert generated.is_relative_to(root/'target/ci/build')
    files=sorted(p for p in generated.rglob('*') if p.is_file());assert files
    with (out/'ui-generated-sha256.txt').open('w') as manifest:
        for p in files:
            with p.open('rb') as h:manifest.write(f'{hashlib.file_digest(h,"sha256").hexdigest()}  {p.relative_to(root)}\n')
    with (out/'ui-root-build.json').open('x') as f:json.dump({'argv':args,'cwd':str(root),'out_dir':os.environ['OUT_DIR'],'externs':records},f,indent=2)
    print('M2E3_ROOT_INVOCATION_VERIFIED',file=sys.stderr,flush=True)
os.execvp(args[0],args)
PYWRAP
chmod +x "$out/dependency-wrapper.py"
start=$SECONDS
rc=0
BOUNDARY_EVIDENCE="$out" RUSTC_WRAPPER="$out/dependency-wrapper.py" timeout --signal=TERM --kill-after=20s 50m cargo test --locked -p solidcraft-ui-egui --lib --profile ci --no-run -v --message-format=json-render-diagnostics > "$out/build.stdout.jsonl" 2> "$out/build.stderr.log" || rc=$?
printf 'cargo=%s\nseconds=%s\n' "$rc" "$((SECONDS-start))" > "$out/build.exit"
cat "$out/build.exit"
tail -n 40 "$out/build.stderr.log"
[[ "$rc" == 0 ]]
python3 -I - "$out" <<'PY'
import hashlib,json,pathlib,sys
out=pathlib.Path(sys.argv[1]);root=pathlib.Path.cwd().resolve()
rows=[json.loads(line) for line in (out/'build.stdout.jsonl').open() if line.startswith('{')]
assert [r['success'] for r in rows if r.get('reason')=='build-finished']==[True]
a=[r for r in rows if r.get('reason')=='compiler-artifact']
ui=[r for r in a if r['target']['name']=='solidcraft_ui_egui' and r.get('executable') and r['profile']['test']]
assert len(ui)==1 and not ui[0]['fresh'],ui
assert set(ui[0]['features'])=={'cadir','default','mesh-convert','solidcore','usage-stats'}
m=json.loads((out/'ui-root-build.json').read_text());assert len(m['externs'])==56
byfile={pathlib.Path(f).resolve():r for r in a for f in r.get('filenames',[])}
prior=json.loads((out/'seed-ui-extern-artifacts.json').read_text());assert set(prior)==set(m['externs'])
for name,raw in m['externs'].items():
    f=pathlib.Path(raw);r=byfile.get(f) or byfile.get(f.with_suffix('.rlib')) or byfile.get(f.with_suffix('.rmeta'))
    assert r is not None and r['package_id']==prior[name]['package_id'] and set(r['features'])==set(prior[name]['features']),name
p=pathlib.Path(ui[0]['executable']).resolve();assert p.is_relative_to(root/'target/ci/deps') and p.is_file() and p.stat().st_size>0
with p.open('rb') as f:h=hashlib.file_digest(f,'sha256').hexdigest()
rel=str(p.relative_to(root));(out/'ui-test-program.sha256').write_text(f'{h}  {rel}\n')
(out/'ui-test-program.json').write_text(json.dumps({'path':rel,'sha256':h,'bytes':p.stat().st_size,'features':ui[0]['features']},indent=2)+'\n')
def read(name):return {p:h for h,p in (l.split('  ',1) for l in (out/name).read_text().splitlines())}
old,new=read('seed-ui-extern-sha256.txt'),read('ui-extern-sha256.txt');assert old.keys()==new.keys()
report={'fresh_reused':sum(r['fresh'] for r in a),'compiled':sum(not r['fresh'] for r in a),'direct_dependencies':56,'changed_extern_files':sum(old[p]!=new[p] for p in old),'binary':rel}
(out/'cargo-reuse.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report))
PY
binary="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$out/ui-test-program.json")"
[[ -x "$binary" ]]
file "$binary" | tee "$out/binary-file.txt"
grep -F 'ELF 64-bit' "$out/binary-file.txt"
ldd "$binary" > "$out/ldd.log"
if grep -F 'not found' "$out/ldd.log"; then exit 1; fi
sha256sum -c "$out/ui-test-program.sha256" > "$out/binary-check.log"
sha256sum -c "$out/ui-extern-sha256.txt" > "$out/ui-extern-check.log"
sha256sum -c "$out/ui-generated-sha256.txt" > "$out/ui-generated-check.log"
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/target-sha256.txt"
sha256sum -c "$out/build-inputs.sha256" > "$out/build-inputs-final.log"
[[ -z "$(git status --porcelain --untracked-files=all)" ]]
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
git diff --exit-code HEAD
free -h > "$out/build-resources-after.txt"
df -h >> "$out/build-resources-after.txt"
printf '%s\n' 'PASS: fresh native UI test executable with verified compiler invocation and dependencies; no functional tests' > "$out/m2e3-result.txt"
