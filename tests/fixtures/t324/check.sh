#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t324-results"
src="$RUNNER_TEMP/t324-source"
h="$RUNNER_TEMP/t324-harness"
mkdir -p "$out" "$h/src"
bundle="$GITHUB_WORKSPACE/tests/fixtures/t324/bundle.json"
test "$(git hash-object "$bundle")" = "$BUNDLE_BLOB"
cp "$bundle" "$out/bundle.json"
git init "$src"
git -C "$src" config core.autocrlf false
git -C "$src" fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/Benny1496/solidcraft.git "$PR_HEAD"
git -C "$src" checkout --detach "$PR_HEAD"
cd "$src"
test "$(git rev-parse HEAD)" = "$PR_HEAD"
test -z "$(git status --porcelain)"
python3 -I - "$bundle" "$out" <<'PY'
import hashlib,json,os,pathlib,subprocess,sys
bundle=json.loads(pathlib.Path(sys.argv[1]).read_text())
out=pathlib.Path(sys.argv[2])
assert bundle["base"]==os.environ["PR_HEAD"]
expected=[
 "assets/locales/pending/drawing-dimension-attention.json",
 "crates/ui-egui/src/drawing_dimension_repair.rs",
 "crates/ui-egui/src/drawing_repair_ui.rs",
 "crates/ui-egui/src/drawing_workspace.rs",
]
assert sorted(f["path"] for f in bundle["files"])==expected
for f in bundle["files"]:
    p=pathlib.Path(f["path"])
    blob=subprocess.check_output(["git","hash-object",str(p)],text=True).strip()
    assert blob==f["base_blob"],(p,blob)
    p.write_bytes(f["content"].encode("utf-8"))
(out/"expected-files.txt").write_text("\n".join(expected)+"\n")
PY
git diff --name-only > "$out/changed-before-format.txt"
cmp "$out/expected-files.txt" "$out/changed-before-format.txt"
# Format only the actual modified modules (no unrelated source files).
rustfmt --edition 2024 --config skip_children=true crates/ui-egui/src/drawing_dimension_repair.rs crates/ui-egui/src/drawing_repair_ui.rs crates/ui-egui/src/drawing_workspace.rs
cargo fmt --all -- --check 2>&1 | tee "$out/format.log"
git diff --check
git diff --name-only > "$out/changed-files.txt"
cmp "$out/expected-files.txt" "$out/changed-files.txt"
git diff --binary --full-index HEAD > "$out/reviewed-candidate.patch"
git add -- assets/locales/pending/drawing-dimension-attention.json crates/ui-egui/src/drawing_dimension_repair.rs crates/ui-egui/src/drawing_repair_ui.rs crates/ui-egui/src/drawing_workspace.rs
git -c user.name='SolidCraft validation' -c user.email='validation@example.invalid' commit -m 'fix(drawings): repair set dimensions and match reference geometry'
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
git diff --check HEAD^ HEAD
test -z "$(git status --porcelain)"
# Exercise the exact pure helpers and the original repair module, without a UI/kernel build.
python3 -I - "$src" "$h" "$out" <<'PY'
import json,pathlib,re,sys,tomllib
src,h,out=map(pathlib.Path,sys.argv[1:])
ui=(src/"crates/ui-egui/src/drawing_repair_ui.rs").read_text()
def region(first,last):
    a=ui.index(first)
    return ui[a:ui.index(last,a)]
pure=region("fn reference_kind(", "#[derive(Default)]")+region("pub fn eligible(", "/// Returns true only after a successful mutation.")
names=["slots_follow_dimension_kind_without_guessing","only_repairable_states_expose_repair_action","candidate_types_match_every_supported_dimension_slot","slot_labels_describe_the_geometry_and_numbered_targets"]
tests=[]
for name in names:
    m=re.search(r"(?m)^    #\[test\]\n    fn "+name+r"\(\) \{",ui)
    assert m, name
    end=ui.index("\n    }",m.end())+6
    tests.append(ui[m.start():end])
repair=(src/"crates/ui-egui/src/drawing_dimension_repair.rs").read_bytes()
(h/"src/drawing_dimension_repair.rs").write_bytes(repair)
locales=json.loads((src/"assets/locales/pending/drawing-dimension-attention.json").read_text())
assert len(locales)==8
expected_keys=set(locales["en"])
assert all(set(messages)==expected_keys for messages in locales.values())
for key,english in locales["en"].items():
    placeholders=sorted(re.findall(r"\{[^{}]+\}",english))
    assert all(sorted(re.findall(r"\{[^{}]+\}",v[key]))==placeholders for v in locales.values()),key
(h/"src/en.json").write_text(json.dumps(locales["en"],ensure_ascii=False))
# Tests copied from production, and independent expected-value assertions on the real English catalog.
extra=r'''
    #[test]
    fn actual_english_labels_are_readable() {
        static EN: solidcraft_ui_text::Catalog = solidcraft_ui_text::Catalog::new("en","English",include_str!("en.json"));
        static CATALOGS: &[&solidcraft_ui_text::Catalog] = &[&EN];
        solidcraft_ui_text::install(CATALOGS);
        assert_eq!(slot_label("linear","a"),"Corner 1");
        assert_eq!(slot_label("angle","b"),"Edge 2");
        assert_eq!(slot_label("faces","a"),"Face 1");
        assert_eq!(slot_label("baseline","origin"),"Origin");
        assert_eq!(slot_label("ordinate","1"),"Target 2");
        assert_eq!(slot_label("chain","0"),"Point 1");
    }
'''
(h/"src/lib.rs").write_text("#![allow(dead_code)]\nuse serde_json::Value;\nmod drawing_dimension_repair;\n"+pure+"\n#[cfg(test)]\nmod tests {\nuse super::*;\nuse serde_json::json;\n"+"\n".join(tests)+extra+"\n}\n")
lock=tomllib.loads((src/"Cargo.lock").read_text())
versions={p["version"] for p in lock["package"] if p["name"]=="serde_json"}
assert len(versions)==1,versions
version=versions.pop()
(h/"Cargo.toml").write_text('[package]\nname="w23-repair-logic-harness"\nversion="0.0.0"\nedition="2024"\n[workspace]\n[dependencies]\nserde_json={version="='+version+'",features=["float_roundtrip"]}\nsolidcraft-ui-text={path='+json.dumps(str(src/"crates/ui-text"))+'}\n')
(h/"Cargo.lock").write_bytes((src/"Cargo.lock").read_bytes())
(out/"harness-source.rs").write_bytes((h/"src/lib.rs").read_bytes())
(out/"locale-check.txt").write_text("PASS: eight catalogs, identical keys and placeholders; new labels validated in the real English catalog\n")
PY
# Avoid parallel installation of the catalog while other label tests run.
cargo test --manifest-path "$h/Cargo.toml" -- --test-threads=1 2>&1 | tee "$out/harness.log"
cp "$h/Cargo.lock" "$out/harness-Cargo.lock"
grep -E 'test result: ok\. 9 passed; 0 failed; 0 ignored' "$out/harness.log"
printf '%s\n' 'PASS: format, patch scope, locale schema, 9 exact-source isolated Rust tests. Full UI/M2 and other review points not tested.' > "$out/result.txt"
