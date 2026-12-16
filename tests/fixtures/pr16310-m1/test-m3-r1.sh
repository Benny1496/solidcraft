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
out=pathlib.Path(sys.argv[1]); archive=out/'m2e3-r1.zip'
digest=hashlib.sha256(archive.read_bytes()).hexdigest()
assert digest=='3eb56831a55ec415d0e646c6f95f6142341931aa50ab392277933032165769e9'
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
    assert z.read('control-commit.txt').decode().strip()=='a9d39d45371912ea9dac737b46877cace4bacdd9'
    p=json.loads(z.read('preflight.json'))
    assert p['tree']=='bb7a2f70b68d31fa80494e75ffe577dc01a4827d'
    assert p['parents']==['fe58b00c7247201a77b23272ffff9777ecf7627d','76441fa1f66087b3757a432401cbba0636aa45bd']
    assert z.read('m2e3-result.txt').decode().startswith('PASS:')
    assert 'cargo=0' in z.read('build.exit').decode().splitlines()
    r=json.loads(z.read('cargo-reuse.json')); assert r['direct_dependencies']==56 and r['changed_extern_files']==0
    assert z.read('input/manifest.json')==(out/'input/manifest.json').read_bytes()
    for n in ('target-sha256.txt','rustc-build.txt','build-inputs.sha256','ui-test-program.json','ui-test-program.sha256','ui-extern-sha256.txt','ui-generated-sha256.txt'):
        (out/('seed-'+n)).write_bytes(z.read(n))
    report={'entries':len(names),'verified':len(hashes),'sha256':digest}
    (out/'seed-archive-verification.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report))
PY
rustc -Vv > "$out/rustc-build.txt"
cmp "$out/seed-rustc-build.txt" "$out/rustc-build.txt"
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/restored-target-sha256.txt"
cmp "$out/seed-target-sha256.txt" "$out/restored-target-sha256.txt"
for n in build-inputs.sha256 ui-test-program.sha256 ui-extern-sha256.txt ui-generated-sha256.txt; do
  sha256sum -c "$out/seed-$n" > "$out/pre-$n.log"
done
binary=target/ci/deps/solidcraft_ui_egui-dd27b402d83771bb
[[ -x "$binary" ]]
file "$binary" > "$out/binary-file.txt"
grep -F 'ELF 64-bit' "$out/binary-file.txt"
ldd "$binary" > "$out/ldd.log"
if grep -F 'not found' "$out/ldd.log"; then exit 1; fi
printf '%s\n' 'PASS: accepted M2-E3-R1 executable and complete restored target verified' | tee "$out/seed-result.txt"
# Keep verified manifests and digest; the original seed ZIP remains on GitHub.
rm -- "$out/m2e3-r1.zip"
export SOLIDCRAFT_GPU=software SOLIDCRAFT_REQUIRE_GPU=1 LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe RUST_MIN_STACK=8388608
free -h > "$out/resources-before.txt"
df -h >> "$out/resources-before.txt"
timeout 60s xvfb-run -a glxinfo -B > "$out/graphics.log" 2>&1
grep -i llvmpipe "$out/graphics.log"
cat > "$out/run-m3.py" <<'PYTEST'
import hashlib,json,pathlib,re,subprocess,sys,time,xml.etree.ElementTree as ET
out=pathlib.Path(sys.argv[1]);root=pathlib.Path.cwd();cwd=root/'crates/ui-egui'
p=json.loads((out/'seed-ui-test-program.json').read_text())
assert p['path']=='target/ci/deps/solidcraft_ui_egui-dd27b402d83771bb'
binary=root/p['path']
assert binary.stat().st_size==p['bytes'] and hashlib.file_digest(binary.open('rb'),'sha256').hexdigest()==p['sha256']
rows=json.loads((out/'input/manifest.json').read_text())['tests']
assert len(rows)==len({r['name'] for r in rows})==30
rows=rows+[{'path':'crates/ui-egui/src/drawing_workspace.rs','name':'workspace_redo_keeps_model_and_drawing_histories_separate'}]
special={
    'w23a_deleted_bore_is_reported_by_real_engine_and_ui_adapter':'w23a_engine_integration_tests',
    'attention_check_drawing_button_reports_findings_without_editing':'repair_through_the_browser',
    'repair_lost_bore_through_visible_buttons_review_confirm_and_undo':'repair_through_the_browser',
}
assert set(special)<={r['name'] for r in rows}
expected=[pathlib.Path(r['path']).stem+'::'+special.get(r['name'],'tests')+'::'+r['name'] for r in rows]
assert len(expected)==len(set(expected))==31
assert {n.split('::')[0]:sum(x.startswith(n.split('::')[0]+'::') for x in expected) for n in expected}=={'drawing_attention_card':4,'drawing_dimension_repair':4,'drawing_dimension_status':4,'drawing_repair_ui':9,'drawing_status_controller':3,'drawing_status_engine':2,'drawing_workspace':5}
(out/'expected-tests.txt').write_text('\n'.join(expected)+'\n')
with (out/'test-list.txt').open('wb') as f:
    rc=subprocess.run(['timeout','--kill-after=5s','60s',str(binary),'--list','--format','terse'],cwd=cwd,stdout=f,stderr=subprocess.STDOUT).returncode
(out/'test-list.exit').write_text(str(rc)+'\n');assert rc==0
available=[l[:-6] for l in (out/'test-list.txt').read_text(errors='replace').splitlines() if l.endswith(': test')]
identity_checks=[{'expected':name,'matches':[x for x in available if x.split('::')[-1]==name.split('::')[-1]]} for name in expected]
(out/'test-identity-checks.json').write_text(json.dumps(identity_checks,indent=2)+'\n')
mismatches=[r for r in identity_checks if r['matches']!=[r['expected']]]
if mismatches:print(json.dumps(mismatches,indent=2),flush=True)
assert not mismatches,mismatches
print(f'PASS: 31 exact test identities in {len(available)} harness tests',flush=True)
logs=out/'cases';logs.mkdir();suite=ET.Element('testsuite',name='pr16310-m3-r1');results=[]
def clean(s):return re.sub(r'[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]','\ufffd',s)
def save():
    suite.attrib.update(tests=str(len(results)),failures=str(sum(r['status']=='FAIL' for r in results)),errors=str(sum(r['status']=='ERROR' for r in results)),skipped='0',time=f'{sum(r["seconds"] for r in results):.3f}')
    tmp=out/'junit.tmp';ET.ElementTree(suite).write(tmp,encoding='utf-8',xml_declaration=True);tmp.replace(out/'junit.xml')
    (out/'case-results.json').write_text(json.dumps(results,indent=2)+'\n')
save();start=time.monotonic()
for i,name in enumerate(expected,1):
    t=time.monotonic();path=logs/f'{i:02d}.log';rc=None;error=None
    remaining=2100-(t-start)
    if remaining<1:
        error='overall function safety budget exhausted';path.write_text(error+'\n')
    else:
        try:
            with path.open('wb') as f:
                rc=subprocess.run(['timeout','--kill-after=10s',str(min(180,max(1,int(remaining))))+'s',str(binary),'--exact',name,'--nocapture','--test-threads=1'],cwd=cwd,stdout=f,stderr=subprocess.STDOUT).returncode
        except OSError as exc:
            error=str(exc);path.write_text(error+'\n')
    elapsed=time.monotonic()-t;raw=path.read_text(errors='replace')
    ok=error is None and rc==0 and f'test {name} ...' in raw and len(re.findall(r'^test result: ok\. 1 passed; 0 failed; 0 ignored;',raw,re.M))==1
    status='PASS' if ok else 'ERROR' if error else 'FAIL'
    results.append({'index':i,'name':name,'group':name.split('::')[0],'exit':rc,'status':status,'seconds':elapsed})
    case=ET.SubElement(suite,'testcase',name=name,classname=name.split('::')[0],time=f'{elapsed:.3f}')
    ET.SubElement(case,'system-out').text=clean(raw)
    if not ok:ET.SubElement(case,'error' if error else 'failure',message=error or 'exact test did not pass').text=clean(raw)
    save();print(f'[{i}/31] {status} {name} ({elapsed:.3f}s, exit={rc})',flush=True)
    if not ok:print(raw,flush=True)
passed=sum(r['status']=='PASS' for r in results)
(out/'test-result.txt').write_text(f'{passed}/31 passed; {31-passed} nonpassing\n')
print((out/'test-result.txt').read_text(),flush=True)
assert len(results)==31 and passed==31
PYTEST
rc=0
xvfb-run -a python3 -I -u "$out/run-m3.py" "$out" > "$out/test.log" 2>&1 || rc=$?
printf 'function=%s\n' "$rc" > "$out/function.exit"
cat "$out/test.log"
for n in build-inputs.sha256 ui-test-program.sha256 ui-extern-sha256.txt ui-generated-sha256.txt; do
  sha256sum -c "$out/seed-$n" > "$out/post-$n.log"
done
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/final-target-sha256.txt"
cmp "$out/seed-target-sha256.txt" "$out/final-target-sha256.txt"
[[ -z "$(git status --porcelain --untracked-files=all)" ]]
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
git diff --exit-code HEAD
free -h > "$out/resources-after.txt"
df -h >> "$out/resources-after.txt"
[[ "$rc" == 0 ]]
grep -Fx '31/31 passed; 0 nonpassing' "$out/test-result.txt"
printf '%s\n' 'PASS: 31 exact native UI function tests; no compilation' > "$out/m3-r1-result.txt"
