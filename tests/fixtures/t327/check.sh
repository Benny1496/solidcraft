#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t327-results"
src="$RUNNER_TEMP/t327-source"
h="$RUNNER_TEMP/t327-harness"
input="$RUNNER_TEMP/t327-input"
mkdir -p "$out" "$h/src"
bundle="$GITHUB_WORKSPACE/tests/fixtures/t327/bundle.json"
test "$(git hash-object "$bundle")" = "$BUNDLE_BLOB"
(cd "$input"; sha256sum --strict -c SHA256SUMS)
printf '%s\n' fa2e3a4389233c4274d847fa400aee35a1cee206 ae52f2186f9597d112808860af6e3060b91e2637 "$PR_HEAD" | cmp - "$input/candidate.txt"
grep -Fx 'PASS: format, patch scope, locale schema, 9 exact-source isolated Rust tests. Full UI/M2 and other review points not tested.' "$input/result.txt"
git init "$src"
git -C "$src" config core.autocrlf false
git -C "$src" fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/Benny1496/solidcraft.git "$PR_HEAD"
git -C "$src" checkout --detach "$PR_HEAD"
cd "$src"
test "$(git rev-parse HEAD)" = "$PR_HEAD"
test -z "$(git status --porcelain)"
git apply --check --index "$input/reviewed-candidate.patch"
git apply --index "$input/reviewed-candidate.patch"
test "$(git write-tree)" = ae52f2186f9597d112808860af6e3060b91e2637
git -c user.name='SolidCraft validation' -c user.email='validation@example.invalid' commit -m 'T324 exact tested repair logic'
python3 -I - "$bundle" "$out" <<'PY'
import json,os,pathlib,subprocess,sys
bundle=json.loads(pathlib.Path(sys.argv[1]).read_text())
out=pathlib.Path(sys.argv[2])
assert bundle["base"]==os.environ["PR_HEAD"]
assert bundle["t324_tree"]=="ae52f2186f9597d112808860af6e3060b91e2637"
expected=sorted([
 "crates/ui-egui/src/drawing_dimension_status.rs",
 "crates/ui-egui/src/drawing_status_controller.rs",
 "crates/ui-egui/src/drawing_status_engine.rs",
 "crates/ui-egui/src/drawing_attention_card.rs",
 "crates/ui-egui/src/drawing_workspace.rs",
 "crates/ui-egui/src/drawing_workspace/browser.rs",
])
assert sorted(f["path"] for f in bundle["files"])==expected
for f in bundle["files"]:
    p=pathlib.Path(f["path"])
    if f["base_blob"] is not None:
        assert subprocess.check_output(["git","hash-object",str(p)],text=True).strip()==f["base_blob"], p
    else:
        assert str(p)=="crates/ui-egui/src/drawing_workspace.rs"
    p.write_bytes(f["content"].encode("utf-8"))
(out/"expected-files.txt").write_text("\n".join(expected)+"\n")
PY
mapfile -t changed < "$out/expected-files.txt"
rustfmt --edition 2024 --config skip_children=true "${changed[@]}"
cargo fmt --all -- --check 2>&1 | tee "$out/format.log"
git diff --check
git diff --name-only > "$out/changed-files.txt"
cmp "$out/expected-files.txt" "$out/changed-files.txt"
if git grep -nE 'with_inspections|pending_inspections|accept_inspections?|dimensions_to_inspect' -- crates/ui-egui/src; then
    echo 'Obsolete inspection API still referenced; refuse candidate' >&2
    exit 1
fi
git diff --binary --full-index HEAD > "$out/t327-only.patch"
git add -- "${changed[@]}"
git -c user.name='SolidCraft validation' -c user.email='validation@example.invalid' commit -m 'fix(drawings): read saved locations, keep repair across scene ticks and enable update'
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
git diff --binary --full-index "$PR_HEAD" HEAD > "$out/reviewed-candidate.patch"
git diff --name-only "$PR_HEAD" HEAD > "$out/all-changed-files.txt"
test "$(wc -l < "$out/all-changed-files.txt")" -eq 9
git diff --check "$PR_HEAD" HEAD
test -z "$(git status --porcelain)"
python3 -I "$GITHUB_WORKSPACE/tests/fixtures/t327/harness.py" "$src" "$h" "$out"
cargo test --manifest-path "$h/Cargo.toml" -- --test-threads=1 2>&1 | tee "$out/harness.log"
cp "$h/Cargo.lock" "$out/harness-Cargo.lock"
grep -E 'test result: ok\. 12 passed; 0 failed; 0 ignored' "$out/harness.log"
printf '%s\n' 'PASS: T324 exact base, combined scope, formatting, static wiring and 12 exact-source isolated status/update tests. Native record bridge, deferred update and full UI/M2 tests remain pending.' > "$out/result.txt"
