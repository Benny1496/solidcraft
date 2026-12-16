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
import hashlib, pathlib, zipfile, sys
out = pathlib.Path(sys.argv[1])
p = out / 'm2c-failure.zip'
assert hashlib.sha256(p.read_bytes()).hexdigest() == 'bcbb8532cc0c69bc6554691e952c2d29eb29c28b76f47d88fcaacaa7b81d09a1'
with zipfile.ZipFile(p) as z:
    assert z.testzip() is None
    hashes = {}
    for line in z.read('SHA256SUMS').decode().splitlines():
        digest, name = line.split('  ', 1)
        name = name.removeprefix('./')
        assert name not in hashes
        assert hashlib.sha256(z.read(name)).hexdigest() == digest, name
        hashes[name] = digest
    names = [n for n in z.namelist() if not n.endswith('/')]
    assert len(names) == len(set(names)) and set(hashes) == set(names) - {'SHA256SUMS'}
    assert z.read('control-commit.txt').decode().strip() == '9cb6c8422bca7087891a5dc95dd8785c05483e82'
    raw = z.read('build.exit').decode()
    (out / 'previous-build.exit').write_text(raw)
    print('Previous M2-C build exit:', raw, flush=True)
PY
python3 -I - "$out" <<'PY'
import hashlib, json, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'm2b.zip'
assert hashlib.sha256(archive.read_bytes()).hexdigest() == 'dba3906a6a48b7969fbc346dd92a4815b51004869846282eee75a648db033d30'
with zipfile.ZipFile(archive) as z:
    assert z.testzip() is None
    names = [n for n in z.namelist() if not n.endswith('/')]
    assert len(names) == len(set(names))
    hashes = {}
    for line in z.read('SHA256SUMS').decode().splitlines():
        digest, name = line.split('  ', 1)
        name = name.removeprefix('./')
        assert name not in hashes and name in names
        assert hashlib.sha256(z.read(name)).hexdigest() == digest, name
        hashes[name] = digest
    assert set(hashes) == set(names) - {'SHA256SUMS'}
    assert z.read('control-commit.txt').decode().strip() == 'd24997ba2aeda01d4b9ec210deb39854f60d6daf'
    p = json.loads(z.read('preflight.json'))
    assert p['tree'] == 'bb7a2f70b68d31fa80494e75ffe577dc01a4827d'
    assert p['parents'] == ['fe58b00c7247201a77b23272ffff9777ecf7627d', '76441fa1f66087b3757a432401cbba0636aa45bd']
    assert z.read('m2b-result.txt').decode().startswith('PASS:')
    assert 'cargo=0' in z.read('build.exit').decode().splitlines()
    for name in ('target-sha256.txt', 'library-sha256.txt', 'rustc-build.txt', 'build-inputs.sha256'):
        (out / ('seed-' + name)).write_bytes(z.read(name))
    (out / 'seed-archive-verification.json').write_text(json.dumps({'entries':len(names),'verified':len(hashes),'sha256':hashlib.sha256(archive.read_bytes()).hexdigest()}, indent=2)+'\n')
PY
rustc -Vv > "$out/rustc-build.txt"
cargo -V > "$out/cargo-build.txt"
cmp "$out/seed-rustc-build.txt" "$out/rustc-build.txt"
sha256sum -c "$out/seed-build-inputs.sha256" > "$out/seed-inputs-check.log"
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/restored-target-sha256.txt"
cmp "$out/seed-target-sha256.txt" "$out/restored-target-sha256.txt"
sha256sum -c "$out/seed-library-sha256.txt" > "$out/seed-library-check.log"
printf '%s\n' 'PASS: M2-B ZIP, all archive checksums, exact restored target and document library' | tee "$out/seed-result.txt"
sha256sum Cargo.toml Cargo.lock crates/doc/Cargo.toml crates/cadmpeg/Cargo.toml crates/io/Cargo.toml crates/render/Cargo.toml crates/geom/Cargo.toml crates/kernel-solidcore/Cargo.toml > "$out/build-inputs.sha256"
free -h > "$out/build-resources-before.txt"
df -h >> "$out/build-resources-before.txt"
export CARGO_BUILD_JOBS=4 CARGO_INCREMENTAL=0
start=$SECONDS
rc=0
timeout --signal=TERM --kill-after=20s 24m cargo build --locked -p solidcraft-doc -p solidcraft-cadmpeg -p solidcraft-render --lib --profile ci --message-format=json-render-diagnostics > "$out/build.stdout.jsonl" 2> "$out/build.stderr.log" || rc=$?
printf 'cargo=%s\nseconds=%s\n' "$rc" "$((SECONDS-start))" > "$out/build.exit"
cat "$out/build.exit"
tail -n 60 "$out/build.stderr.log"
[[ "$rc" == 0 ]]
python3 -I - "$out" <<'PY'
import json, pathlib, sys
out=pathlib.Path(sys.argv[1])
rows=[json.loads(line) for line in (out/'build.stdout.jsonl').open()]
assert [r['success'] for r in rows if r.get('reason')=='build-finished']==[True]
a=[r for r in rows if r.get('reason')=='compiler-artifact']
for name in ('solidcraft_doc', 'solidcraft_cadmpeg', 'solidcraft_render'):
    assert any(r['target']['name']==name and 'lib' in r['target']['kind'] for r in a), name
assert any(r['target']['name']=='solidcraft_cadmpeg' and 'lib' in r['target']['kind'] and not r['fresh'] for r in a)
report={'fresh_reused':sum(r['fresh'] for r in a),'compiled':sum(not r['fresh'] for r in a),'foundation':[{'name':r['target']['name'],'fresh':r['fresh'],'features':r['features']} for r in a if r['target']['name'] in ('solidcraft_geom','solidcraft_kernel_solidcore','solidcraft_doc','solidcraft_cadmpeg','solidcraft_render')]}
(out/'cargo-reuse.json').write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps(report))
PY
sha256sum target/ci/libsolidcraft_doc.rlib target/ci/libsolidcraft_cadmpeg.rlib target/ci/libsolidcraft_render.rlib > "$out/library-sha256.txt"
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/target-sha256.txt"
sha256sum -c "$out/build-inputs.sha256" > "$out/build-inputs-final.log"
[[ -z "$(git status --porcelain --untracked-files=all)" ]]
[[ "$(git rev-parse HEAD^{tree})" == "$tree" ]]
git diff --exit-code HEAD
free -h > "$out/build-resources-after.txt"
df -h >> "$out/build-resources-after.txt"
printf '%s\n' 'PASS: cadmpeg and render libraries with verified document checkpoint; IO build still pending; no functional tests' > "$out/m2c-r1-result.txt"
