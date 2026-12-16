#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/pr16310-m1"
cd "$RUNNER_TEMP/pr16310-source"
head=fe58b00c7247201a77b23272ffff9777ecf7627d
main=76441fa1f66087b3757a432401cbba0636aa45bd
tree=bb7a2f70b68d31fa80494e75ffe577dc01a4827d
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
[[ "$(git show -s --format=%P HEAD)" == "$head $main" ]]
[[ -z "$(git status --porcelain --untracked-files=all)" ]]
[[ "$CACHE_HIT" == true ]]
python3 -I - "$out" <<'PY'
import hashlib,json,pathlib,sys,zipfile
out=pathlib.Path(sys.argv[1]); a=out/'m3-r1.zip'
digest=hashlib.sha256(a.read_bytes()).hexdigest()
assert digest=='63cff3c0df3a956c69821597f228f8a27e1af2ab0bcf9af86d36e7df78ecb53e'
with zipfile.ZipFile(a) as z:
    assert z.testzip() is None
    names=[n for n in z.namelist() if not n.endswith('/')]
    assert len(names)==len(set(names))==200
    hashes={}
    for line in z.read('SHA256SUMS').decode().splitlines():
        h,n=line.split('  ',1); n=n.removeprefix('./')
        assert n not in hashes and n in names
        assert hashlib.sha256(z.read(n)).hexdigest()==h,n
        hashes[n]=h
    assert set(hashes)==set(names)-{'SHA256SUMS'}
    assert z.read('control-commit.txt').decode().strip()=='883c1426a18f378554fe2d40fde292714ddd5643'
    p=json.loads(z.read('preflight.json'))
    assert p['tree']=='bb7a2f70b68d31fa80494e75ffe577dc01a4827d'
    assert p['parents']==['fe58b00c7247201a77b23272ffff9777ecf7627d','76441fa1f66087b3757a432401cbba0636aa45bd']
    r=json.loads(z.read('case-results.json'))
    assert len(r)==len({x['name'] for x in r})==31 and all(x['status']=='PASS' and x['exit']==0 for x in r)
    assert z.read('function.exit').decode().strip()=='function=0'
    assert z.read('input/manifest.json')==(out/'input/manifest.json').read_bytes()
    assert z.read('seed-target-sha256.txt')==z.read('restored-target-sha256.txt')==z.read('final-target-sha256.txt')
    for n in ('seed-target-sha256.txt','seed-build-inputs.sha256','seed-rustc-build.txt','seed-ui-test-program.sha256'):
        (out/n).write_bytes(z.read(n))
    (out/'m3-r1-archive-verification.json').write_text(json.dumps({'entries':len(names),'verified':len(hashes),'sha256':digest},indent=2)+'\n')
PY
rm -- "$out/m3-r1.zip"
rustc -Vv > "$out/rustc-build.txt"
cmp "$out/seed-rustc-build.txt" "$out/rustc-build.txt"
cargo clippy --version > "$out/clippy-version.txt"
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/restored-target-sha256.txt"
cmp "$out/seed-target-sha256.txt" "$out/restored-target-sha256.txt"
sha256sum -c "$out/seed-build-inputs.sha256" > "$out/pre-build-inputs.sha256.log"
sha256sum -c "$out/seed-ui-test-program.sha256" > "$out/pre-ui-test-program.sha256.log"
git diff --name-only -z "$main" HEAD > "$out/clippy-paths.nul"
cargo metadata --no-deps --format-version 1 --locked > "$out/metadata.json"
python3 -I scripts/ci/affected.py --paths "$out/clippy-paths.nul" --metadata "$out/metadata.json" | tee "$out/official-affected.txt"
python3 -I scripts/ci/affected.py --paths "$out/clippy-paths.nul" --metadata "$out/metadata.json" --owners | tee "$out/official-owners.txt"
export CARGO_BUILD_JOBS=4 CARGO_INCREMENTAL=0
export CARGO_LOG=cargo::core::compiler::fingerprint=info
free -h > "$out/resources-before.txt"; df -h >> "$out/resources-before.txt"
printf '%s\n' 'cargo clippy -p solidcraft-ui-egui --all-targets --profile ci --locked --message-format=json-render-diagnostics -- -D warnings' > "$out/clippy-command.txt"
start=$SECONDS
set +e
timeout --signal=TERM --kill-after=20s 48m cargo clippy -p solidcraft-ui-egui --all-targets --profile ci --locked --message-format=json-render-diagnostics -- -D warnings 2>&1 | tee "$out/clippy.log"
codes=("${PIPESTATUS[@]}")
set -e
printf 'cargo=%s\ntee=%s\nseconds=%s\n' "${codes[0]}" "${codes[1]}" "$((SECONDS-start))" > "$out/clippy.exit"
free -h > "$out/resources-after.txt"; df -h >> "$out/resources-after.txt"
sha256sum -c "$out/seed-build-inputs.sha256" > "$out/post-build-inputs.sha256.log"
[[ -z "$(git status --porcelain --untracked-files=all)" ]]
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
git diff --exit-code HEAD
[[ "${codes[0]}" == 0 && "${codes[1]}" == 0 ]]
python3 -I - "$out" <<'PY'
import json,pathlib,sys
out=pathlib.Path(sys.argv[1]); rows=[]
for line in (out/'clippy.log').open():
    if line.startswith('{'):
        try: rows.append(json.loads(line))
        except json.JSONDecodeError: pass
finished=[r for r in rows if r.get('reason')=='build-finished']
assert len(finished)==1 and finished[0]['success'] is True
art=[r for r in rows if r.get('reason')=='compiler-artifact']
ui=[r for r in art if '/crates/ui-egui#' in r.get('package_id','') or r.get('manifest_path','').endswith('/crates/ui-egui/Cargo.toml')]
assert ui and any(not r.get('fresh') for r in ui), 'no fresh UI lint artifact'
meta=json.loads((out/'metadata.json').read_text())
pkg=next(p for p in meta['packages'] if p['name']=='solidcraft-ui-egui')
required={t['name'] for t in pkg['targets'] if not t.get('required-features') and set(t['kind'])&{'lib','test','bin','example','bench'}}
actual={r['target']['name'] for r in ui}
assert required<=actual,(required,actual)
report={'scope':'solidcraft-ui-egui --all-targets','official_scope':(out/'official-affected.txt').read_text(),'required_targets':sorted(required),'actual_targets':sorted(actual),'fresh_ui_records':sum(not r.get('fresh') for r in ui),'total_artifacts':len(art),'reused_artifacts':sum(bool(r.get('fresh')) for r in art)}
(out/'clippy-summary.json').write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps(report))
PY
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/m4a-target-sha256.txt"
printf '%s\n' 'PASS: direct UI Clippy, all targets, warnings denied; not full workspace acceptance' > "$out/m4a-result.txt"
