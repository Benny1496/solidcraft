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
archive = out / 'm2c-r2.zip'
digest = hashlib.sha256(archive.read_bytes()).hexdigest()
assert digest == 'e3099478ba3e2a38eb9c1742fa478e5a8dbfb0b0d1741abebe8e39dddc0f170a'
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
    assert z.read('control-commit.txt').decode().strip() == '60345986dd07af84e97ebe50f9e37af50de1fcf5'
    p = json.loads(z.read('preflight.json'))
    assert p['tree'] == 'bb7a2f70b68d31fa80494e75ffe577dc01a4827d'
    assert p['parents'] == ['fe58b00c7247201a77b23272ffff9777ecf7627d', '76441fa1f66087b3757a432401cbba0636aa45bd']
    assert z.read('m2c-r2-result.txt').decode().startswith('PASS:')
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
printf '%s\n' 'PASS: M2-C-R2 archive, full restored target and three libraries' | tee "$out/seed-result.txt"
sha256sum Cargo.toml Cargo.lock crates/engine/Cargo.toml crates/engine-app/Cargo.toml crates/ui-egui/Cargo.toml > "$out/build-inputs.sha256"
free -h > "$out/build-resources-before.txt"
df -h >> "$out/build-resources-before.txt"
export CARGO_BUILD_JOBS=4 CARGO_INCREMENTAL=0
export CARGO_LOG=cargo::core::compiler::fingerprint=info
start=$SECONDS
rc=0
timeout --signal=TERM --kill-after=20s 40m cargo build --locked -p solidcraft-engine -p solidcraft-engine-app --features solidcraft-engine/bundled-render-library,solidcraft-engine/profile,solidcraft-engine/test-support,solidcraft-engine/usage-stats,solidcraft-engine-app/test-support --lib --profile ci --message-format=json-render-diagnostics > "$out/build.stdout.jsonl" 2> "$out/build.stderr.log" || rc=$?
printf 'cargo=%s\nseconds=%s\n' "$rc" "$((SECONDS-start))" > "$out/build.exit"
cat "$out/build.exit"
tail -n 80 "$out/build.stderr.log"
[[ "$rc" == 0 ]]
python3 -I - "$out" <<'PY'
import json, pathlib, sys
out=pathlib.Path(sys.argv[1])
rows=[json.loads(line) for line in (out/'build.stdout.jsonl').open()]
assert [r['success'] for r in rows if r.get('reason')=='build-finished']==[True]
a=[r for r in rows if r.get('reason')=='compiler-artifact']
expected={'solidcraft_engine':{'plugins','solidcore','mesh-convert','cadir','bundled-render-library','profile','test-support','usage-stats'},'solidcraft_engine_app':{'solidcore','test-support'}}
for name, features in expected.items():
    assert any(r['target']['name']==name and 'lib' in r['target']['kind'] and not r['fresh'] and features <= set(r['features']) for r in a), name
report={'fresh_reused':sum(r['fresh'] for r in a),'compiled':sum(not r['fresh'] for r in a),'libraries':[{'name':r['target']['name'],'fresh':r['fresh'],'features':r['features']} for r in a if r['target']['name'] in ('solidcraft_geom','solidcraft_kernel_solidcore','solidcraft_doc','solidcraft_io','solidcraft_render','solidcraft_engine','solidcraft_engine_app')]}
(out/'cargo-reuse.json').write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps(report))
PY
sha256sum target/ci/libsolidcraft_engine.rlib target/ci/libsolidcraft_engine_app.rlib > "$out/library-sha256.txt"
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/target-sha256.txt"
sha256sum -c "$out/build-inputs.sha256" > "$out/build-inputs-final.log"
[[ -z "$(git status --porcelain --untracked-files=all)" ]]
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
git diff --exit-code HEAD
free -h > "$out/build-resources-after.txt"
df -h >> "$out/build-resources-after.txt"
printf '%s\n' 'PASS: fresh Engine and Engine-App libraries with required UI test features; no functional tests' > "$out/m2d-result.txt"
