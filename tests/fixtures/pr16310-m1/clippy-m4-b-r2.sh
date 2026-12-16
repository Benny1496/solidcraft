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
out=pathlib.Path(sys.argv[1]); a=out/'m4-a.zip'
digest=hashlib.sha256(a.read_bytes()).hexdigest()
assert digest=='e25fc9ec652635841341a6fadbc8d703ba391ee86641cd915c70bbd4c3b1c211'
with zipfile.ZipFile(a) as z:
    assert z.testzip() is None
    names=[n for n in z.namelist() if not n.endswith('/')]
    assert len(names)==len(set(names))==157
    hashes={}
    for line in z.read('SHA256SUMS').decode().splitlines():
        h,n=line.split('  ',1); n=n.removeprefix('./')
        assert n not in hashes and n in names
        assert hashlib.sha256(z.read(n)).hexdigest()==h,n
        hashes[n]=h
    assert set(hashes)==set(names)-{'SHA256SUMS'}
    assert z.read('control-commit.txt').decode().strip()=='ba99066447b7c5ab9ea6dcbc0aa705351c8a62eb'
    p=json.loads(z.read('preflight.json'))
    assert p['tree']=='bb7a2f70b68d31fa80494e75ffe577dc01a4827d'
    assert p['parents']==['fe58b00c7247201a77b23272ffff9777ecf7627d','76441fa1f66087b3757a432401cbba0636aa45bd']
    r=json.loads(z.read('clippy-summary.json'))
    assert r['scope']=='solidcraft-ui-egui --all-targets' and len(r['required_targets'])==7 and set(r['required_targets'])<=set(r['actual_targets'])
    assert z.read('official-affected.txt').decode()=='full=true\npackages=\n'
    assert 'cargo=0' in z.read('clippy.exit').decode().splitlines() and 'tee=0' in z.read('clippy.exit').decode().splitlines()
    assert z.read('m4a-result.txt').decode().startswith('PASS:')
    meta=json.loads(z.read('metadata.json')); assert len(meta['workspace_members'])==72 and set(meta['workspace_members'])=={p['id'] for p in meta['packages']}
    (out/'accepted-workspace-packages.json').write_text(json.dumps(sorted(p['name'] for p in meta['packages']))+'\n')
    assert z.read('input/manifest.json')==(out/'input/manifest.json').read_bytes()
    assert z.read('seed-target-sha256.txt')==z.read('restored-target-sha256.txt')
    for n in ('seed-target-sha256.txt','seed-build-inputs.sha256','seed-rustc-build.txt','seed-ui-test-program.sha256'):
        (out/n).write_bytes(z.read(n))
    (out/'m4-a-archive-verification.json').write_text(json.dumps({'entries':len(names),'verified':len(hashes),'sha256':digest},indent=2)+'\n')
PY
rm -- "$out/m4-a.zip"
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
grep -Fxq 'full=true' "$out/official-affected.txt"
python3 -I - "$out" <<'PY'
import pathlib,json,sys
out=pathlib.Path(sys.argv[1]); m=json.loads((out/'metadata.json').read_text())
assert set(m['workspace_members'])=={p['id'] for p in m['packages']}
assert sorted(p['name'] for p in m['packages'])==json.loads((out/'accepted-workspace-packages.json').read_text())
PY
export CARGO_BUILD_JOBS=2 CARGO_INCREMENTAL=0
export CARGO_LOG=cargo::core::compiler::fingerprint=info
free -h > "$out/resources-before.txt"; df -h >> "$out/resources-before.txt"
printf '%s\n' 'cargo clippy --workspace --all-targets --profile ci --locked --message-format=json-render-diagnostics -- -D warnings' > "$out/clippy-command.txt"
# Sample runner resources independently of the Cargo JSON stream.
resource_monitor() {
  while :; do
    {
      printf '\n[resources] %s\n' "$(date -u +%FT%TZ)"
      free -m
      df -h "$PWD"
      for f in /sys/fs/cgroup/memory.current /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory.events /sys/fs/cgroup/memory.pressure; do
        if [[ -r "$f" ]]; then printf '%s\n' "$f"; cat "$f"; fi
      done
      ps -eo pid,comm,rss,pcpu --sort=-rss | head -n 12 || true
    } 2>&1 | tee -a "$out/resources-live.log"
    sleep 15
  done
}
resource_monitor &
monitor_pid=$!
stop_monitor() { kill "$monitor_pid" 2>/dev/null || true; wait "$monitor_pid" 2>/dev/null || true; }
trap stop_monitor EXIT
printf 'CARGO_BUILD_JOBS=%s\n' "$CARGO_BUILD_JOBS" | tee "$out/cargo-jobs.txt"
start=$SECONDS
set +e
timeout --signal=TERM --kill-after=20s 45m cargo clippy --workspace --all-targets --profile ci --locked --message-format=json-render-diagnostics -- -D warnings 2>&1 | tee "$out/clippy.log"
codes=("${PIPESTATUS[@]}")
set -e
stop_monitor
trap - EXIT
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
meta=json.loads((out/'metadata.json').read_text())
by_manifest={p['manifest_path']:p for p in meta['packages']}
coverage={p['name']:[] for p in meta['packages']}
for r in art:
    p=by_manifest.get(r.get('manifest_path'))
    if p:
        coverage[p['name']].append({'target':r['target']['name'],'kind':r['target']['kind'],'features':r.get('features',[]),'fresh':r.get('fresh')})
missing=sorted(n for n,rs in coverage.items() if not rs)
report={'scope':'--workspace --all-targets','official_scope':(out/'official-affected.txt').read_text(),'workspace_packages':len(coverage),'packages_with_artifacts':len(coverage)-len(missing),'missing_packages':missing,'total_artifacts':len(art),'reused_artifacts':sum(bool(r.get('fresh')) for r in art),'coverage':coverage}
(out/'clippy-summary.json').write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps({k:v for k,v in report.items() if k!='coverage'}))
assert not missing,missing
PY
find target/ci -type f -print0 | sort -z | xargs -0 sha256sum > "$out/m4b-target-sha256.txt"
printf '%s\n' 'PASS: official workspace Clippy, all targets, warnings denied' > "$out/m4b-result.txt"
