#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t354-a"
test "$(git rev-parse HEAD^{tree})" = 2aa6ba8420f0cc35d5de4f9a0b714d785e27baa4
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
test "$C4_CACHE_HIT" = true
python3 -I - "$out" <<'PY'
import hashlib, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'c4-reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == 'f1efcae979241789b4e98cb70e3610cc3e2302112e27e2a25d4670e624e8deb6'
with zipfile.ZipFile(archive) as z:
    names = z.namelist()
    assert len(set(names)) == len(names)
    assert z.testzip() is None
    data = z.read('SHA256SUMS').decode().splitlines()
    for name in ('target-sha256.txt','sccache-sha256.txt','engine-test-program.sha256','engine-test-program.json','source-sha256.txt','test-inventory.json'):
        member = z.read(name)
        assert f'{hashlib.sha256(member).hexdigest()}  ./{name}' in data, name
        (out / ('c4-' + name)).write_bytes(member)
archive.unlink()
PY
for spec in target sccache; do
  manifest="$out/c4-$spec-sha256.txt"
  test -s "$manifest"
  if [ "$spec" = target ]; then
    find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/c4-restored-$spec.txt"
  else
    (cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/c4-restored-$spec.txt"
  fi
  cmp "$manifest" "$out/c4-restored-$spec.txt"
done
cmp "$out/c4-source-sha256.txt" "$out/source-sha256.txt"
cmp "$out/c4-test-inventory.json" "$out/test-inventory.json"
sha256sum -c "$out/source-sha256.txt"
python3 -I - "$out" <<'PY'
import json, os, pathlib, re, sys
out = pathlib.Path(sys.argv[1])
info = json.loads((out / 'c4-engine-test-program.json').read_text())
path = info['path']
assert re.fullmatch(r'target/ci/deps/solidcraft_engine-[0-9a-f]{16}', path), path
assert info['fresh'] is False and info['profile']['test'] is True
assert re.fullmatch(r'[0-9a-f]{64}', info['sha256'])
record = f"{info['sha256']}  {path}\n"
assert record == (out / 'c4-engine-test-program.sha256').read_text()
assert record.rstrip('\n') in (out / 'c4-restored-target.txt').read_text().splitlines()
assert pathlib.Path(path).is_file() and os.access(path, os.X_OK)
assert pathlib.Path(path).stat().st_size == info['bytes'] > 0
(out / 'binary-path.txt').write_text(path+'\n')
(out / 'binary-sha256.txt').write_text(record)
PY
sha256sum -c "$out/binary-sha256.txt" | tee "$out/binary-precheck.txt"
ldd "$(cat "$out/binary-path.txt")" > "$out/ldd.txt"
if grep -q 'not found' "$out/ldd.txt"; then cat "$out/ldd.txt"; exit 1; fi

