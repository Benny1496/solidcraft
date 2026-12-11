#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t354-a"
test "$(git rev-parse HEAD^{tree})" = 2aa6ba8420f0cc35d5de4f9a0b714d785e27baa4
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
test "$E3D_CACHE_HIT" = true
python3 -I - "$out" <<'PY'
import hashlib, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'e3d-reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == '808119cbf79b93e07aa913fdc2d67f243a94ced915c732eb57f38ceadccdd391'
with zipfile.ZipFile(archive) as z:
    names = z.namelist()
    assert len(set(names)) == len(names)
    assert z.testzip() is None
    data = z.read('SHA256SUMS').decode().splitlines()
    for name in ('target-sha256.txt','sccache-sha256.txt','ui-test-program.sha256','accepted-engine.sha256','protected-prior-libraries.sha256','ui-extern-sha256.txt','ui-generated-sha256.txt','source-sha256.txt','test-inventory.json'):
        member = z.read(name)
        assert f'{hashlib.sha256(member).hexdigest()}  ./{name}' in data, name
        (out / ('e3d-' + name)).write_bytes(member)
archive.unlink()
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
sha256sum -c "$out/source-sha256.txt"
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
binary=target/ci/t354-e3d/solidcraft_ui_egui-092aecc4f11a23a8
test -x "$binary"
test "$(wc -l < "$out/e3d-ui-test-program.sha256")" = 1
grep -Ex "[0-9a-f]{64}  $binary" "$out/e3d-ui-test-program.sha256"
grep -Fx "$(cat "$out/e3d-ui-test-program.sha256")" "$out/e3d-restored-target.txt"
for manifest in ui-test-program.sha256 accepted-engine.sha256 protected-prior-libraries.sha256 ui-extern-sha256.txt ui-generated-sha256.txt; do
  run_gate "pre-$manifest" sha256sum -c "$out/e3d-$manifest"
done
export SOLIDCRAFT_GPU=software SOLIDCRAFT_REQUIRE_GPU=1 LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe RUST_MIN_STACK=8388608
run_gate graphics timeout 60s xvfb-run -a glxinfo -B
grep -i llvmpipe "$out/graphics.stdout.log"
run_gate ui-ldd ldd "$binary"
run_gate engine-ldd ldd target/ci/deps/solidcraft_engine-cb05ded59e51b3d2
if grep -F 'not found' "$out/ui-ldd.stdout.log" "$out/engine-ldd.stdout.log"; then exit 1; fi
cat > "$out/run-ui.py" <<'PYTEST'
import hashlib, json, pathlib, re, subprocess, sys, time, xml.etree.ElementTree as E
out=pathlib.Path(sys.argv[1])
binary=pathlib.Path('target/ci/t354-e3d/solidcraft_ui_egui-092aecc4f11a23a8').resolve()
cwd=pathlib.Path('crates/ui-egui').resolve()
rows=json.loads((out/'inputs.json').read_text())['inventory']
assert len(rows)==len({r['name'] for r in rows})==22
names=[r['name'] for r in rows if r['path']=='crates/ui-egui/src/drawing_workspace.rs']
assert len(names)==len(set(names))==4
expected=['drawing_workspace::tests::'+n for n in names]
data=('\n'.join(expected)+'\n').encode()
assert hashlib.sha256(data).hexdigest()=='2ab41d777560ff47cbd7309d84eef73656304a72e2fe7616adcf3b33c4a6325a'
(out/'expected-ui-full.txt').write_bytes(data)
with (out/'test-list.txt').open('wb') as f:
    listing=subprocess.run(['timeout','--kill-after=5s','60s',str(binary),'--list','--format','terse'],cwd=cwd,stdout=f,stderr=subprocess.STDOUT)
(out/'test-list.exit').write_text(f'{listing.returncode}\n')
assert listing.returncode==0
available=[l[:-6] for l in (out/'test-list.txt').read_text(errors='replace').splitlines() if l.endswith(': test')]
for name,full in zip(names,expected):
    assert [x for x in available if x.split('::')[-1]==name]==[full],name
(out/'selected.txt').write_bytes(data)
print(f'PASS: 4 exact identities in {len(available)} harness tests',flush=True)
logs=out/'cases'; logs.mkdir()
suite=E.Element('testsuite',name='solidcraft-ui-egui-w23-t354-f')
failures=errors=0
def xml_safe(s):
    return re.sub(r'[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]','\ufffd',s)
def save_junit():
    cases=suite.findall('testcase')
    suite.attrib.update(tests=str(len(cases)),failures=str(failures),errors=str(errors),skipped='0',time=f'{sum(float(c.attrib["time"]) for c in cases):.3f}')
    tmp=out/'junit.tmp'; E.ElementTree(suite).write(tmp,encoding='utf-8',xml_declaration=True); tmp.replace(out/'junit.xml')
save_junit()
with (out/'case-results.tsv').open('w') as report,(out/'test.log').open('w') as log:
    report.write('index\tname\texit\tstatus\tseconds\n'); report.flush()
    for i,name in enumerate(expected,1):
        start=time.monotonic(); path=logs/f'{i:02d}.log'; rc='not-started'; error=None
        print(f'[{i}/4] {name}',flush=True)
        try:
            with path.open('wb') as f:
                rc=subprocess.run(['timeout','--kill-after=10s','180s',str(binary),'--exact',name,'--nocapture','--test-threads=1'],cwd=cwd,stdout=f,stderr=subprocess.STDOUT).returncode
        except OSError as exc:
            error=str(exc)
            with path.open('ab') as f: f.write(error.encode('utf-8','replace'))
        elapsed=time.monotonic()-start; raw=path.read_text(errors='replace')
        ok=error is None and rc==0 and f'test {name} ...' in raw and len(re.findall(r'^test result: ok\. 1 passed; 0 failed; 0 ignored;',raw,re.M))==1
        case=E.SubElement(suite,'testcase',name=name,time=f'{elapsed:.3f}')
        E.SubElement(case,'system-out').text=xml_safe(raw)
        if error is not None:
            errors+=1; status='ERROR'; E.SubElement(case,'error',message='test process could not run').text=xml_safe(error)
        elif not ok:
            failures+=1; status='FAIL'; E.SubElement(case,'failure',message='nonpassing exact test').text=xml_safe(raw)
        else: status='PASS'
        report.write(f'{i}\t{name}\t{rc}\t{status}\t{elapsed:.3f}\n'); report.flush()
        log.write(f'{name}\n{raw}\n'); log.flush(); save_junit()
        print(raw,flush=True); print(f'{status} ({elapsed:.3f}s, exit={rc})',flush=True)
passed=len(suite.findall('testcase'))-failures-errors
(out/'test-result.txt').write_text(f'{passed}/4 passed; {failures} failed; {errors} errors\n')
assert len(suite.findall('testcase'))==4 and passed==4
PYTEST
function_rc=0
run_gate function xvfb-run -a python3 -u "$out/run-ui.py" "$out" || function_rc=$?
for manifest in ui-test-program.sha256 accepted-engine.sha256 protected-prior-libraries.sha256 ui-extern-sha256.txt ui-generated-sha256.txt; do
  run_gate "post-$manifest" sha256sum -c "$out/e3d-$manifest"
done
run_gate source-postcheck sha256sum -c "$out/source-sha256.txt"
test "$(git rev-parse HEAD^{tree})" = 2aa6ba8420f0cc35d5de4f9a0b714d785e27baa4
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/final-target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/final-sccache-sha256.txt"
cmp "$out/e3d-target-sha256.txt" "$out/final-target-sha256.txt"
cmp "$out/e3d-sccache-sha256.txt" "$out/final-sccache-sha256.txt"
test "$function_rc" = 0
grep -Fx '4/4 passed; 0 failed; 0 errors' "$out/test-result.txt"
printf '%s\n' 'PASS: four exact native UI tests, no compilation' > "$out/result.txt"
