#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t354-a"
test "$(git rev-parse HEAD^{tree})" = 2aa6ba8420f0cc35d5de4f9a0b714d785e27baa4
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
test "$E3CR1_CACHE_HIT" = true
python3 -I - "$out" <<'PY'
import hashlib, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
archive = out / 'e3c-r1-reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == 'fb0cc408acf1855c820252d6db052d3e6b7d4fe8d1fb9624c9d897418ab9513d'
with zipfile.ZipFile(archive) as z:
    names = z.namelist()
    assert len(set(names)) == len(names)
    assert z.testzip() is None
    data = z.read('SHA256SUMS').decode().splitlines()
    for name in ('target-sha256.txt','sccache-sha256.txt','accepted-engine.sha256','protected-prior-libraries.sha256','ui-root-boundary.json','ui-extern-sha256.txt','ui-generated-sha256.txt','dependency-boundary-check.txt','source-sha256.txt','test-inventory.json'):
        member = z.read(name)
        assert f'{hashlib.sha256(member).hexdigest()}  ./{name}' in data, name
        (out / ('e3c-r1-' + name)).write_bytes(member)
archive.unlink()
PY
for spec in target sccache; do
  manifest="$out/e3c-r1-$spec-sha256.txt"
  test -s "$manifest"
  if [ "$spec" = target ]; then
    find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/e3c-r1-restored-$spec.txt"
  else
    (cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/e3c-r1-restored-$spec.txt"
  fi
  cmp "$manifest" "$out/e3c-r1-restored-$spec.txt"
done
cmp "$out/e3c-r1-source-sha256.txt" "$out/source-sha256.txt"
cmp "$out/e3c-r1-test-inventory.json" "$out/test-inventory.json"
printf '%s\n' '3fad6ac15f15e17d9d328bec7b26922b630b53a96c3c07e42ade3255d1aa7ad4  target/ci/deps/solidcraft_engine-cb05ded59e51b3d2' > "$out/accepted-engine.sha256"
cmp "$out/e3c-r1-accepted-engine.sha256" "$out/accepted-engine.sha256"
sha256sum -c "$out/accepted-engine.sha256"
cp "$out/e3c-r1-protected-prior-libraries.sha256" "$out/protected-prior-libraries.sha256"
test -s "$out/protected-prior-libraries.sha256"
sha256sum -c "$out/protected-prior-libraries.sha256"
grep -Fx 'PASS: 57 direct dependency inputs verified; root deliberately not compiled' "$out/e3c-r1-dependency-boundary-check.txt"
mkdir -p "$SCCACHE_DIR"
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
  test "${codes[0]}" = 0 && test "${codes[1]}" = 0 && test "$err_rc" = 0
}
sccache --version | tee "$out/sccache-version.txt"
grep -F '0.16.0' "$out/sccache-version.txt"
command -v cc
command -v c++
command -v pkg-config
if [ "$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo)" -lt 8388608 ]; then
  swap_file="$RUNNER_TEMP/t354-e3d.swap"
  sudo fallocate -l 8G "$swap_file"
  sudo chmod 600 "$swap_file"
  sudo mkswap "$swap_file"
  sudo swapon "$swap_file"
fi
free -h > "$out/pre-build-resources.txt"
df -h >> "$out/pre-build-resources.txt"
for f in ui-root-boundary.json ui-extern-sha256.txt ui-generated-sha256.txt; do
  cp "$out/e3c-r1-$f" "$out/$f"
done
export PINNED_RUSTC="$(rustup which rustc)"
# Verify the archived root invocation and its inputs before replay.
python3 - "$out" <<'PYREPLAY'
import json, os, pathlib, re, sys
out = pathlib.Path(sys.argv[1])
root = pathlib.Path.cwd().resolve()
m = json.loads((out / 'ui-root-boundary.json').read_text())
a = m['argv']
assert m['wrapper_exit'] == 86 and pathlib.Path(m['cwd']).resolve() == root
assert pathlib.Path(a[0]).resolve() == pathlib.Path(os.environ['PINNED_RUSTC']).resolve()
assert a[a.index('--crate-name')+1] == 'solidcraft_ui_egui' and '--test' in a
assert 'crates/ui-egui/src/lib.rs' in a and 'opt-level=1' in a and 'debuginfo=line-tables-only' in a
assert a[a.index('--out-dir')+1] == str(root/'target/ci/deps')
externs = [a[i+1].split('=',1)[1] for i,x in enumerate(a[:-1]) if x=='--extern']
manifest = {line.split('  ',1)[1] for line in (out/'ui-extern-sha256.txt').read_text().splitlines()}
assert len(set(externs)) == 57 and {str(pathlib.Path(p).relative_to(root)) for p in externs} <= manifest
assert (out/'ui-generated-sha256.txt').read_text().strip()
assert pathlib.Path(m['env']['OUT_DIR']).is_relative_to(root/'target/ci/build')
assert m['env']['CARGO_PKG_VERSION'] == '0.61.0'
assert set(m['env']) <= {k for k in m['env'] if k.startswith(('CARGO_PKG_', 'CARGO_MANIFEST_', 'CARGO_BIN_EXE_')) or k in {'CARGO_CRATE_NAME','CARGO_PRIMARY_PACKAGE','CARGO_TARGET_TMPDIR','OUT_DIR','LD_LIBRARY_PATH','RUST_MIN_STACK'}}
assert [x for x in a if x.startswith('extra-filename=')] == ['extra-filename=-092aecc4f11a23a8']
for i,x in enumerate(a[:-1]):
    if x == '-L' and a[i+1].startswith('native='):
        p = pathlib.Path(a[i+1].split('=',1)[1]); assert p.is_dir() and p.is_relative_to(root/'target/ci/build'), p
# Preserve the original invocation except for the isolated output directory.
new = a.copy(); new[new.index('--out-dir')+1] = str(root/'target/ci/t354-e3d')
assert sum(x!=y for x,y in zip(a,new)) == 1
(out/'replay-argv.json').write_text(json.dumps(new,indent=2)+'\n')
PYREPLAY
run_gate extern-precheck sha256sum -c "$out/ui-extern-sha256.txt"
run_gate generated-precheck sha256sum -c "$out/ui-generated-sha256.txt"
test ! -e target/ci/t354-e3d
mkdir target/ci/t354-e3d
cat > "$out/replay.py" <<'PYRUN'
import json, os, pathlib, sys
out = pathlib.Path(sys.argv[1])
m = json.loads((out/'ui-root-boundary.json').read_text())
a = json.loads((out/'replay-argv.json').read_text())
env = os.environ.copy()
for key in list(env):
    if key.startswith(('CARGO_PKG_','CARGO_MANIFEST_','CARGO_BIN_EXE_')) or key in {'CARGO_CRATE_NAME','CARGO_PRIMARY_PACKAGE','CARGO_TARGET_TMPDIR','OUT_DIR','RUSTC_WRAPPER','RUSTC_WORKSPACE_WRAPPER'}:
        env.pop(key)
env.update(m['env'])
os.chdir(m['cwd'])
os.execve(a[0], a, env)
PYRUN
started=$(date +%s)
run_gate build python3 "$out/replay.py" "$out"
printf '%s\n' "$(( $(date +%s) - started ))" > "$out/build-seconds.txt"
binary=target/ci/t354-e3d/solidcraft_ui_egui-092aecc4f11a23a8
test -x "$binary"
file "$binary" | tee "$out/binary-file.txt"
grep -F 'ELF 64-bit' "$out/binary-file.txt"
run_gate ldd ldd "$binary"
if grep -F 'not found' "$out/ldd.stdout.log"; then exit 1; fi
sha256sum "$binary" > "$out/ui-test-program.sha256"
stat -c '%s' "$binary" > "$out/ui-test-program-bytes.txt"
run_gate engine-test-postcheck sha256sum -c "$out/accepted-engine.sha256"
run_gate protected-libraries-postcheck sha256sum -c "$out/protected-prior-libraries.sha256"
run_gate extern-postcheck sha256sum -c "$out/ui-extern-sha256.txt"
run_gate generated-postcheck sha256sum -c "$out/ui-generated-sha256.txt"
run_gate source-postcheck sha256sum -c "$out/source-sha256.txt"
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
test "$(git rev-parse HEAD^{tree})" = 2aa6ba8420f0cc35d5de4f9a0b714d785e27baa4
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/sccache-sha256.txt"
test -s "$out/target-sha256.txt"
test -s "$out/sccache-sha256.txt"
cmp "$out/e3c-r1-sccache-sha256.txt" "$out/sccache-sha256.txt"
python3 - "$out" <<'PYPOST'
import pathlib, sys
out = pathlib.Path(sys.argv[1])
def read(name):
    return {p:h for h,p in (line.split(maxsplit=1) for line in (out/name).read_text().splitlines())}
previous, current = read('e3c-r1-target-sha256.txt'), read('target-sha256.txt')
assert previous.items() <= current.items()
added = set(current) - set(previous)
base = 'target/ci/t354-e3d/solidcraft_ui_egui-092aecc4f11a23a8'
assert added == {base, base + '.d'}, sorted(added)
PYPOST
du -sh target/ci "$SCCACHE_DIR" "$HOME/.cargo/registry" > "$out/cache-size.txt"
printf '%s\n' 'PASS: native UI test program linked using verified original rustc flags; no function tests run' > "$out/result.txt"
