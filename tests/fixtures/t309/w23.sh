#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t321/results-final"
engine="$RUNNER_TEMP/t321-archive"
src="$RUNNER_TEMP/t309-source"
export CARGO_HOME="$RUNNER_TEMP/t309-cargo"
export CARGO_TARGET_DIR="$src/target"
export CARGO_TERM_COLOR=never
cd "$src"
test "$(git rev-parse HEAD)" = "$CANDIDATE_COMMIT"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test "$(git rev-parse HEAD^)" = "$MAIN"
(cd "$engine"; sha256sum --strict -c SHA256SUMS)
cmp "$engine/native-tests.json" "$out/native-tests.json"
python3 -I - "$out" <<'PY'
import json,pathlib,re,sys
out=pathlib.Path(sys.argv[1])
names=json.loads((out/'native-tests.json').read_text())
assert len(names)==len(set(names))==10
assert all(re.fullmatch(r'[a-z0-9_]+',n) for n in names)
assert 'the_open_assembly_sheet_follows_a_deleted_holder' in names
(out/'filter.txt').write_text('test(/(^|::)('+'|'.join(names)+')$/)\n')
PY
filter=$(cat "$out/filter.txt")
xvfb-run -a -s '-screen 0 1280x720x24 +extension GLX -nolisten tcp' cargo nextest list --archive-file "$engine/engine-tests.tar.zst" --workspace-remap . --extract-to . --extract-overwrite --profile ci --ignore-default-filter -E "$filter" --message-format json > "$out/list.raw"
python3 -I - "$out" "$engine" <<'PY'
import json,pathlib,re,shutil,subprocess,sys
out,engine=map(pathlib.Path,sys.argv[1:])
root=pathlib.Path.cwd().resolve()
raw=(out/'list.raw').read_text().lstrip()
if not raw.startswith('{'):
    a,b,raw=raw.split('\n',2)
    assert re.fullmatch(r'\s*Extracting .+ to .+',a),a
    assert re.fullmatch(r'\s*Extracted \d+ files? to .+ in [\d.]+s',b),b
data=json.loads(raw)
suite=data['rust-suites']['solidcraft-engine']
want=set(json.loads((out/'native-tests.json').read_text()))
exact=[n for n,c in suite['testcases'].items() if c['filter-match']['status']=='matches' and not c['ignored']]
assert len(exact)==10 and {n.rsplit('::',1)[-1] for n in exact}==want,exact
(out/'selected-identities.json').write_text(json.dumps(sorted(exact))+'\n')
meta=json.loads((root/'target/nextest/binaries-metadata.json').read_text())
assert set(meta['rust-binaries'])=={'solidcraft-engine'}
binary=meta['rust-binaries']['solidcraft-engine']
assert binary['kind']=='lib'
target=meta['rust-build-meta']
assert target['target-directory']==str(root/'target')
assert pathlib.Path(binary['binary-path']).parent==root/'target/ci/deps'
assert re.fullmatch(r'solidcraft_engine-[0-9a-f]+',pathlib.Path(binary['binary-path']).name)
outdir=target['build-script-out-dirs'][binary['package-id']]
assert re.fullmatch(r'ci/build/solidcraft-engine-[0-9a-f]+/out',outdir),outdir
dest=root/'target'/outdir/'package-inputs'
assert (engine/'package-input-paths.txt').read_text().splitlines()==[str(dest.relative_to(root))]
resources=(root/'crates/engine/package-inputs.txt').read_text().splitlines()
assert resources and len(resources)==len(set(resources))
for rel in resources:
    p=pathlib.PurePosixPath(rel)
    assert not p.is_absolute() and '..' not in p.parts and str(p)==rel
    src=root/p
    dst=dest/p
    assert src.is_file() and src.resolve()==src and dst.resolve()==dst
    assert subprocess.check_output(['git','hash-object',str(src)])==subprocess.check_output(['git','rev-parse','HEAD:'+rel])
    dst.parent.mkdir(parents=True,exist_ok=True)
    if dst.exists():
        assert dst.is_file() and dst.read_bytes()==src.read_bytes()
    else:
        shutil.copyfile(src,dst)
    assert dst.read_bytes()==src.read_bytes()
(out/'restored-resource-paths.txt').write_text('\n'.join(resources)+'\n')
PY
sha256sum --strict -c "$engine/engine-binaries.sha256"
test ! -e target/nextest/ci/junit.xml
(while :; do { date -u +%FT%TZ; free -m; df -m .; } | tee -a "$out/resources.log"; sleep 60; done) &
monitor=$!
trap 'kill "$monitor" 2>/dev/null || true; wait "$monitor" 2>/dev/null || true' EXIT
set +e
xvfb-run -a -s '-screen 0 1280x720x24 +extension GLX -nolisten tcp' cargo nextest run --binaries-metadata target/nextest/binaries-metadata.json --cargo-metadata target/nextest/cargo-metadata.json --workspace-remap . --target-dir-remap "$PWD/target" --profile ci --ignore-default-filter -E "$filter" --no-tests=fail --no-fail-fast --retries 0 --test-threads 2 2>&1 | tee "$out/nextest.log"
codes=("${PIPESTATUS[@]}")
set -e
printf '%s\n' "${codes[0]}" > "$out/nextest-exit.txt"
printf '%s\n' "${codes[1]}" > "$out/tee-exit.txt"
if [[ -f target/nextest/ci/junit.xml ]]; then cp target/nextest/ci/junit.xml "$out/junit.xml"; fi
test "${codes[1]}" -eq 0
test "${codes[0]}" -eq 0 || test "${codes[0]}" -eq 100
test -s "$out/junit.xml"
cargo xtask known-failing --junit "$out/junit.xml" --nextest-exit "${codes[0]}" 2>&1 | tee "$out/known-failing.log"
python3 -I - "$out" <<'PY'
import json,pathlib,sys,xml.etree.ElementTree as ET
out=pathlib.Path(sys.argv[1])
want=set(json.loads((out/'selected-identities.json').read_text()))
actual={}
for suite in ET.parse(out/'junit.xml').getroot().iter('testsuite'):
    for c in suite.findall('testcase'):
        if c.find('skipped') is not None:
            continue
        n=c.attrib['name']
        assert suite.attrib['name']=='solidcraft-engine' and n not in actual,(suite.attrib['name'],n)
        actual[n]=not any(c.find(k) is not None for k in ('failure','error'))
(out/'w23-outcomes.json').write_text(json.dumps(actual,sort_keys=True)+'\n')
assert set(actual)==want and len(actual)==10 and all(actual.values()),actual
PY
test "${codes[0]}" -eq 0
sha256sum --strict -c "$engine/engine-binaries.sha256"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test -z "$(git status --porcelain --untracked-files=no)"
printf '%s\n' 'PASS: 10/10 W23 native tests; no GUI acceptance claimed' > "$out/result.txt"
