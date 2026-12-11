#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t353-d3d"
mkdir -p "$out"
pin=f9317d66df514a36107da10785c8dd7bbae1b2f1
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
cp tests/fixtures/t353-b1/{candidate.patch,inputs.json} "$out/"
git rev-parse HEAD > "$out/workflow-source.txt"
printf '%s\n' '539f7cfa069e167e7e452779f8c56ba482e9c8482e229178632016e35a634936  candidate.patch' 'bc1655043d5894aa7d8bd58761f1439afec785144d8556b91f5da6f057a45733  inputs.json' > "$out/input-manifest.sha256"
(cd "$out" && sha256sum -c input-manifest.sha256)
run_gate fetch timeout --signal=TERM --kill-after=20s 8m git fetch --depth=2 --no-tags https://github.com/tangency-labs/solidcraft.git "$pin"
git switch --detach FETCH_HEAD
test "$(git rev-parse HEAD)" = "$pin"
git update-ref refs/remotes/origin/main "$pin"
git rev-parse HEAD HEAD^{tree} > "$out/source.txt"
python3 - "$out" "$pin" <<'PY'
import hashlib, json, pathlib, subprocess, sys
out = pathlib.Path(sys.argv[1])
m = json.loads((out / 'inputs.json').read_text())
assert m['base'] == sys.argv[2]
assert len(m['files']) == len({f['path'] for f in m['files']}) == 5
assert len(m['pins']) == 18
for path, blob in m['pins'].items():
    assert subprocess.check_output(['git', 'hash-object', path], text=True).strip() == blob, path
for f in m['files']:
    p = pathlib.Path(f['path'])
    assert subprocess.check_output(['git', 'hash-object', str(p)], text=True).strip() == f['base_blob'], p
    assert hashlib.sha256(p.read_bytes()).hexdigest() == f['base_sha256'], p
(out / 'expected-paths.txt').write_text(''.join(f"{p}\n" for p in sorted(f['path'] for f in m['files'])))
print('PASS: 18 configuration blob pins and five base file SHA256/blob pairs')
PY
run_gate patch-check git apply --index --check "$out/candidate.patch"
run_gate patch-apply git apply --index "$out/candidate.patch"
run_gate diff-check git diff --cached --check
git diff --cached --name-only | sort > "$out/changed-files.txt"
diff -u "$out/expected-paths.txt" "$out/changed-files.txt"
git diff --cached --numstat > "$out/numstat.txt"
awk '{a+=$1; d+=$2; n++} END {exit !(n==5 && a==726 && d==65)}' "$out/numstat.txt"
git diff --cached --binary > "$out/applied.patch"
run_gate reverse-check git apply --index --reverse --check "$out/candidate.patch"
git -c user.name='SolidCraft isolated test' -c user.email='test@invalid.example' -c commit.gpgsign=false commit -m 'test: W23 T353 isolated validation snapshot'
test "$(git rev-parse HEAD^)" = "$pin"
git diff --check HEAD^ HEAD
git rev-parse HEAD HEAD^{tree} > "$out/candidate.txt"
git diff --name-only -z "$pin" HEAD > "$out/changed-paths.nul"
python3 - "$out" <<'PY'
import hashlib, json, pathlib, re, subprocess, sys
out = pathlib.Path(sys.argv[1])
m = json.loads((out / 'inputs.json').read_text())
paths = {f['path']: f['sha256'] for f in m['files']}
paths.update({p: hashlib.sha256(pathlib.Path(p).read_bytes()).hexdigest() for p in m['pins']})
for p, h in paths.items():
    assert hashlib.sha256(pathlib.Path(p).read_bytes()).hexdigest() == h, p
(out / 'source-sha256.txt').write_text(''.join(f'{h}  {p}\n' for p, h in sorted(paths.items())))
names = {r['name']: r['path'] for r in m['inventory']}
assert len(names) == len(m['inventory']) == 22
found = {n: [] for n in names}
pattern = re.compile(r'\bfn\s+(' + '|'.join(map(re.escape, names)) + r')\s*\(')
tracked = subprocess.check_output(['git', 'ls-files', '-z', '--', '*.rs']).decode().split('\0')
for path in filter(None, tracked):
    for match in pattern.finditer(pathlib.Path(path).read_text(encoding='utf-8')):
        found[match.group(1)].append(path)
(out / 'test-inventory.json').write_text(json.dumps(found, indent=2) + '\n')
assert all(found[n] == [p] for n, p in names.items()), found
print('PASS: five candidate SHA256 checks and 22 unique test names across tracked Rust files')
PY
rustc -Vv > "$out/rustc.txt"
cargo -V > "$out/cargo.txt"
rustfmt --version > "$out/rustfmt.txt"
test "$(rustc --version | cut -d' ' -f2)" = 1.99.1
git status --porcelain --untracked-files=no > "$out/pre-git-status.txt"
test ! -s "$out/pre-git-status.txt"
printf '%s\n' 'PASS: static source reconstruction' > "$out/preflight.txt"
# Same-base exact checkpoint; verify every restored file before Cargo.
test "$(git rev-parse HEAD^{tree})" = 6a54ef5c8f927c77f0ea18c388fa5bee1a562f6f
printf '%s\n' '43e260debbfebf41b7186fad22631e777b599f4b7741cc821c35072a9e036970  source-sha256.txt' 'f22d5e4e9ced367e774ce5bc140d9e6b1235c1882fec80d011044851f3ae6369  rustc.txt' > "$out/d3c-r1-source-reference.sha256"
(cd "$out" && sha256sum -c d3c-r1-source-reference.sha256)
test "$(uname -m)" = x86_64
grep -Fx 'VERSION_ID="24.04"' /etc/os-release
printf '%s\n' "$SEED_CACHE_HIT" > "$out/seed-cache-hit.txt"
test "$SEED_CACHE_HIT" = true
test -d target/ci
test -d "$SCCACHE_DIR"
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/restored-target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/restored-sccache-sha256.txt"
test "$(wc -l < "$out/restored-target-sha256.txt")" = 10452
test "$(wc -l < "$out/restored-sccache-sha256.txt")" = 1239
printf '%s\n' '3b7f9f48b800d76b694e752741e4ef131bb600ee1a1ee7b31013903eb47aeb79  restored-target-sha256.txt' '2f3e4ee638430a00b8e3617303464b3577098c36d8c6f01ddec0849afa0e0a3e  restored-sccache-sha256.txt' > "$out/restore-reference.sha256"
(cd "$out" && sha256sum -c restore-reference.sha256)
printf '%s\n' 'D3C-R1 same-base cache exact; 10452 target files and 1239 compiler objects verified' > "$out/cache-origin.txt"
printf '%s\n' '06001ebb0c850831c21363f1953eeebf58add2e7f29d03b9887a69f9c338a3dd  target/ci/deps/solidcraft_engine-27a2f59b2e3f8716' > "$out/engine-test-program.sha256"
run_gate binary-precheck sha256sum -c "$out/engine-test-program.sha256"
test -x target/ci/deps/solidcraft_engine-27a2f59b2e3f8716
test "$(stat -c %s target/ci/deps/solidcraft_engine-27a2f59b2e3f8716)" = 1326575168
test "$(git hash-object vendor/egui/crates/egui/Cargo.toml)" = a16d8cf417bb2873700bbabe62737cb096eedc4d
sha256sum crates/window-gpu/Cargo.toml crates/viewport-gpu/Cargo.toml crates/ui-kit/Cargo.toml vendor/egui/crates/egui/Cargo.toml > "$out/ui-manifest-sha256.txt"
cat > "$out/d1-ui-libraries-sha256.txt" <<'HASHES'
378bb606d40bd6136db36f169942f4bb17779a3785e7b5081c8ecb60c1a934bc  target/ci/deps/libsolidcraft_window_gpu-ee557c7d64e61b1e.rlib
8f4d4c9ff5cfa613e51c6680e757a9bc3ddd1c70a2546b446c1ab5f2e359f8e9  target/ci/deps/libsolidcraft_viewport_gpu-75f569223f8825fc.rlib
d34f2295cfe5c8a4f8b7193027c480ef00bc55af84fbbcbe1db0649e71774946  target/ci/deps/libsolidcraft_ui_kit-67856330722a6c42.rlib
HASHES
run_gate d1-libraries-precheck sha256sum -c "$out/d1-ui-libraries-sha256.txt"
printf '%s\n' '5dbda652c54e0e2b12b50857fda0dbd9cb19eaa34a91db4d8733238d0b716ea2  target/ci/deps/libsolidcraft_engine-ec85911c926c488a.rlib' > "$out/d2-engine-stable.sha256"
run_gate d2-engine-precheck sha256sum -c "$out/d2-engine-stable.sha256"
printf '%s\n' '97a4eb5278e8bf1679afc718c4ca199b3375ff84822fb0bdd5b09207e0d1eed9  target/ci/deps/libsolidcraft_engine-2aedd3a9e271b51c.rlib' > "$out/d3a-r1-engine-stable.sha256"
run_gate d3a-r1-engine-precheck sha256sum -c "$out/d3a-r1-engine-stable.sha256"
cat > "$out/d3b-ui-libraries-sha256.txt" <<'HASHES'
c5ab967e0153e9b25a9067a7b67fa18bbcb3b4931c63e5461280c8774b28a6e5  target/ci/deps/libsolidcraft_window_gpu-01e9eb26c5dc1310.rlib
aa589287ce28b67336447464d1baae38ba0398417106d1fa8092713bbc1d757b  target/ci/deps/libsolidcraft_viewport_gpu-da58ddfb8ec263ea.rlib
a5802932dcf329e160a73eaf689e5e239df61d9b2f901133e0405928b0d3fd1f  target/ci/deps/libsolidcraft_ui_kit-d2000c9880c591fe.rlib
HASHES
run_gate d3b-libraries-precheck sha256sum -c "$out/d3b-ui-libraries-sha256.txt"
sccache --version | tee "$out/sccache-version.txt"
grep -F '0.16.0' "$out/sccache-version.txt"
command -v cc
command -v c++
command -v pkg-config
if [ "$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo)" -lt 8388608 ]; then
  sudo fallocate -l 8G "$RUNNER_TEMP/t353-d3d.swap"
  sudo chmod 600 "$RUNNER_TEMP/t353-d3d.swap"
  sudo mkswap "$RUNNER_TEMP/t353-d3d.swap"
  sudo swapon "$RUNNER_TEMP/t353-d3d.swap"
fi
free -h > "$out/pre-build-resources.txt"
df -h >> "$out/pre-build-resources.txt"
export PINNED_RUSTC="$(rustup which rustc)"
# Verify the archived root invocation and its inputs before replay.
python3 - "$out" <<'PYREPLAY'
import hashlib, json, os, pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
root = pathlib.Path.cwd().resolve()
archive = out / 'reference.zip'
with archive.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == '13495b14b3a4d1adf3a0a42e98f674547b949e51a4b42e7e517c0fb81612c89a'
with zipfile.ZipFile(archive) as z:
    assert z.testzip() is None
    for name, digest in {
        'ui-root-boundary.json':'1ac242b9ef3e7448ba2ac7299451da0a5dd068765bfd6f3f49c2b2ca2442f1b3',
        'ui-extern-sha256.txt':'9fa1772b667a5b7ef64568c2355d21f2950bc664d69977ebec6bf1a32cb38136',
        'ui-generated-sha256.txt':'71bd80c72d5d7e88ebc4bc4c622b893de0e931439145d68cde36409a53001a1b',
    }.items():
        data = z.read(name)
        assert hashlib.sha256(data).hexdigest() == digest, name
        (out / name).write_bytes(data)
archive.unlink()
m = json.loads((out / 'ui-root-boundary.json').read_text())
a = m['argv']
assert m['wrapper_exit'] == 86 and pathlib.Path(m['cwd']).resolve() == root
assert pathlib.Path(a[0]).resolve() == pathlib.Path(os.environ['PINNED_RUSTC']).resolve()
assert a[a.index('--crate-name')+1] == 'solidcraft_ui_egui' and '--test' in a
assert 'crates/ui-egui/src/lib.rs' in a and 'opt-level=1' in a and 'debuginfo=line-tables-only' in a
assert a[a.index('--out-dir')+1] == str(root/'target/ci/deps')
externs = [a[i+1].split('=',1)[1] for i,x in enumerate(a[:-1]) if x=='--extern']
manifest = {line.split('  ',1)[1] for line in (out/'ui-extern-sha256.txt').read_text().splitlines()}
assert len(externs) == len(manifest) == 57 and {str(pathlib.Path(p).relative_to(root)) for p in externs} == manifest
assert len((out/'ui-generated-sha256.txt').read_text().splitlines()) == 104
assert pathlib.Path(m['env']['OUT_DIR']).is_relative_to(root/'target/ci/build')
assert m['env']['CARGO_PKG_VERSION'] == '0.60.1'
for i,x in enumerate(a[:-1]):
    if x == '-L' and a[i+1].startswith('native='):
        p = pathlib.Path(a[i+1].split('=',1)[1]); assert p.is_dir() and p.is_relative_to(root/'target/ci/build'), p
# Preserve the original invocation except for the isolated output directory.
new = a.copy(); new[new.index('--out-dir')+1] = str(root/'target/ci/t353-d3d')
assert sum(x!=y for x,y in zip(a,new)) == 1
(out/'replay-argv.json').write_text(json.dumps(new,indent=2)+'\n')
PYREPLAY
run_gate extern-precheck sha256sum -c "$out/ui-extern-sha256.txt"
run_gate generated-precheck sha256sum -c "$out/ui-generated-sha256.txt"
test "$(git hash-object crates/ui-egui/build.rs)" = 1a1535561362d070a78a5b3cd4df1e924b2dee1f
test ! -e target/ci/t353-d3d
mkdir target/ci/t353-d3d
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
binary=target/ci/t353-d3d/solidcraft_ui_egui-303063bd213c4857
test -x "$binary"
file "$binary" | tee "$out/binary-file.txt"
grep -F 'ELF 64-bit' "$out/binary-file.txt"
run_gate ldd ldd "$binary"
! grep -F 'not found' "$out/ldd.stdout.log"
sha256sum "$binary" > "$out/ui-test-program.sha256"
stat -c '%s' "$binary" > "$out/ui-test-program-bytes.txt"
run_gate binary-postcheck sha256sum -c "$out/engine-test-program.sha256"
run_gate d1-libraries-postcheck sha256sum -c "$out/d1-ui-libraries-sha256.txt"
run_gate d2-engine-postcheck sha256sum -c "$out/d2-engine-stable.sha256"
run_gate d3a-engine-postcheck sha256sum -c "$out/d3a-r1-engine-stable.sha256"
run_gate d3b-libraries-postcheck sha256sum -c "$out/d3b-ui-libraries-sha256.txt"
run_gate extern-postcheck sha256sum -c "$out/ui-extern-sha256.txt"
run_gate generated-postcheck sha256sum -c "$out/ui-generated-sha256.txt"
run_gate source-postcheck sha256sum -c "$out/source-sha256.txt"
run_gate ui-manifest-postcheck sha256sum -c "$out/ui-manifest-sha256.txt"
git status --porcelain --untracked-files=no > "$out/final-git-status.txt"
test ! -s "$out/final-git-status.txt"
test "$(git rev-parse HEAD^{tree})" = 6a54ef5c8f927c77f0ea18c388fa5bee1a562f6f
find target/ci -type f -print0 | sort -z | xargs -0 -r sha256sum > "$out/target-sha256.txt"
(cd "$SCCACHE_DIR" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$out/sccache-sha256.txt"
python3 - "$out" <<'PYFINAL'
import pathlib, sys
out = pathlib.Path(sys.argv[1])
def manifest(n):
    return dict(line.split('  ',1)[::-1] for line in (out/n).read_text().splitlines())
old,new = manifest('restored-target-sha256.txt'),manifest('target-sha256.txt')
assert all(new.get(p)==v for p,v in old.items())
assert (out/'restored-sccache-sha256.txt').read_bytes() == (out/'sccache-sha256.txt').read_bytes()
assert all(new.get(p)==v for p,v in manifest('ui-test-program.sha256').items())
PYFINAL
run_gate ui-binary-finalcheck sha256sum -c "$out/ui-test-program.sha256"
du -sh target/ci "$SCCACHE_DIR" "$HOME/.cargo/registry" > "$out/cache-size.txt"
printf '%s\n' 'PASS: T353-D3D isolated UI root compiled with recorded CI flags; only output directory changed; no functional tests; cache save follows' > "$out/result.txt"
