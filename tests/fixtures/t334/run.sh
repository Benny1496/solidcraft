#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t334-results"
a="$RUNNER_TEMP/t334-archive"
e="$RUNNER_TEMP/t334-evidence"
mkdir -p "$out"
(cd "$a"; sha256sum --strict -c SHA256SUMS)
(cd "$e"; sha256sum --strict -c SHA256SUMS)
printf '%s  %s\n' 3ef12eeda4d6ece99f00f976391f489a720814f6fa14b34d316c9347d3a2c5d1 "$a/ui-tests.tar.zst" | sha256sum -c
test "$(stat -c %s "$a/ui-tests.tar.zst")" = 397553844
cmp "$a/SHA256SUMS" "$e/archive-manifest.txt"
cmp "$a/candidate.txt" "$e/candidate.txt"
cmp "$a/expected-tests.txt" "$e/expected-tests.txt"
test "$(cat "$e/archive-exit.txt")" = 0
test "$(cat "$e/tee-exit.txt")" = 0
printf '%s\n' c14813e43b27445dbcdb20793709edbe254ba53a "$CANDIDATE_TREE" "$MAIN_NEW" | cmp - "$a/candidate.txt"
git fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/tangency-labs/solidcraft.git "$MAIN_NEW"
git switch --detach FETCH_HEAD
test "$(git rev-parse HEAD)" = "$MAIN_NEW"
git apply --check --index "$a/source.patch"
git apply --index "$a/source.patch"
test "$(git write-tree)" = "$CANDIDATE_TREE"
git diff --cached --name-only | cmp - "$a/merged-pr-files.txt"
export GIT_AUTHOR_DATE="$(cat "$a/commit-date.txt")"
export GIT_COMMITTER_DATE="$GIT_AUTHOR_DATE"
git -c user.name='SolidCraft validation' -c user.email='validation@example.invalid' commit --no-gpg-sign -m 'T333 exact T332 native source'
test "$(git rev-parse HEAD)" = c14813e43b27445dbcdb20793709edbe254ba53a
git update-ref refs/remotes/origin/main "$MAIN_NEW"
git rev-parse HEAD:Cargo.lock HEAD:.config/nextest.toml HEAD:rust-toolchain.toml | cmp - "$a/source-blobs.txt"
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
cp "$a/expected-tests.txt" "$out/"
cp "$a/SHA256SUMS" "$out/archive-manifest.txt"
rustc -vV | tee "$out/rust.txt"
cargo nextest --version | tee "$out/nextest-version.txt"
grep -Eq '^cargo-nextest 0\.9\.150( |$)' "$out/nextest-version.txt"
test "$PWD" = /home/runner/work/solidcraft/solidcraft
filter=$(python3 -I - "$out" <<'PY'
import pathlib,sys,re
n=(pathlib.Path(sys.argv[1])/'expected-tests.txt').read_text().splitlines()
assert len(n)==len(set(n))==20
assert all(re.fullmatch(r'[a-zA-Z0-9_]+(?:::[a-zA-Z0-9_]+)+',x) for x in n)
print('package(=solidcraft-ui-egui) & ('+' | '.join('test(='+x+')' for x in n)+')')
PY
)
printf '%s\n' "$filter" > "$out/filter.txt"
# Extract via nextest, then restore source-verified runtime resources before execution.
cargo nextest list --archive-file "$a/ui-tests.tar.zst" --workspace-remap . --extract-to . --extract-overwrite --profile ci --ignore-default-filter -E "$filter" --message-format json > "$out/list.raw"
python3 -I - "$out" "$e" <<'PY'
import pathlib,sys,json,hashlib,shutil,subprocess
out,e=map(pathlib.Path,sys.argv[1:])
root=pathlib.Path.cwd()
raw=(out/'list.raw').read_text()
data=json.loads(raw[raw.index('{'):])
want=set((out/'expected-tests.txt').read_text().splitlines())
actual=[]
for suite in data['rust-suites'].values():
    for n,c in suite['testcases'].items():
        if c['filter-match']['status']=='matches' and not c['ignored']:
            assert suite['package-name']=='solidcraft-ui-egui'
            actual.append(n)
assert len(actual)==20 and set(actual)==want
(out/'selected.json').write_text(json.dumps(sorted(actual)))
records=json.loads((e/'package-inputs.json').read_text())
assert len(records)==267 and len({r['path'] for r in records})==267
for r in records:
    p,s=map(pathlib.PurePosixPath,(r['path'],r['source']))
    assert not p.is_absolute() and not s.is_absolute() and '..' not in p.parts and '..' not in s.parts
    assert p.parts[:2]==('ci','build') and 'package-inputs' in p.parts
    src=root/s; dst=root/'target'/p
    assert src.resolve()==src and dst.resolve()==dst
    assert subprocess.check_output(['git','hash-object',str(src)])==subprocess.check_output(['git','rev-parse','HEAD:'+str(s)])
    assert hashlib.sha256(src.read_bytes()).hexdigest()==r['sha256']
    dst.parent.mkdir(parents=True,exist_ok=True)
    if not dst.exists(): shutil.copyfile(src,dst)
    assert hashlib.sha256(dst.read_bytes()).hexdigest()==r['sha256']
(out/'restored-count.txt').write_text(str(len(records)))
PY
test ! -e target/nextest/ci/junit.xml
set +e
xvfb-run -a -s '-screen 0 1280x720x24 +extension GLX -nolisten tcp' cargo nextest run --binaries-metadata target/nextest/binaries-metadata.json --cargo-metadata target/nextest/cargo-metadata.json --workspace-remap . --target-dir-remap "$PWD/target" --profile ci --ignore-default-filter -E "$filter" --no-tests=fail --no-fail-fast --retries 0 --test-threads 2 2>&1 | tee "$out/nextest.log"
codes=("${PIPESTATUS[@]}")
set -e
printf '%s\n' "${codes[0]}" > "$out/nextest-exit.txt"
printf '%s\n' "${codes[1]}" > "$out/tee-exit.txt"
if test -s target/nextest/ci/junit.xml; then cp target/nextest/ci/junit.xml "$out/junit.xml"; fi
test "${codes[1]}" = 0
test -s "$out/junit.xml"
python3 -I - "$out" <<'PY'
import pathlib,sys,json,xml.etree.ElementTree as ET
out=pathlib.Path(sys.argv[1]); want=set((out/'expected-tests.txt').read_text().splitlines()); actual={}
for suite in ET.parse(out/'junit.xml').getroot().iter('testsuite'):
    for c in suite.findall('testcase'):
        n=c.attrib['name']
        if c.find('skipped') is not None:
            assert n not in want
            continue
        assert suite.attrib['name']=='solidcraft-ui-egui' and n not in actual
        actual[n]=not any(c.find(k) is not None for k in ('failure','error'))
(out/'outcomes.json').write_text(json.dumps(actual,indent=2))
assert set(actual)==want and len(actual)==20 and all(actual.values())
PY
test "${codes[0]}" = 0
cargo xtask known-failing --junit "$out/junit.xml" --nextest-exit 0 2>&1 | tee "$out/known-failing.log"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
test -z "$(git status --porcelain --untracked-files=no)"
echo 'PASS: 20/20 native UI tests from verified T333 archive; no full CI or standalone desktop test.' | tee "$out/result.txt"
