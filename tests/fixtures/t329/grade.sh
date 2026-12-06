#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t329-results"
input="$RUNNER_TEMP/t329-input"
mkdir -p "$out"
(cd "$input"; sha256sum --strict -c SHA256SUMS) | tee "$out/t328-check.txt"
printf '%s\n' 817a00ac1e7d42280afc415b18638c2f72ca93f7 700191d1ab4dcbd8d6ca5120d76ce4b569387976 ef1296bcb384de826e6ff02ba1cc2914d578face | cmp - "$input/candidate.txt"
test "$(cat "$input/nextest-exit.txt")" = 0
test "$(cat "$input/tee-exit.txt")" = 0
grep -F 'unknown argument' "$input/known-failing.log" | grep -F -- '--nextest-exit'
git fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/Benny1496/solidcraft.git "$PR_HEAD"
git switch --detach FETCH_HEAD
test "$(git rev-parse HEAD)" = "$PR_HEAD"
git apply --check --index "$input/reviewed-candidate.patch"
git apply --index "$input/reviewed-candidate.patch"
test "$(git write-tree)" = "$TESTED_TREE"
git diff --cached --check
git diff --cached --name-only > "$out/changed-files.txt"
cmp "$input/changed-files.txt" "$out/changed-files.txt"
test "$(wc -l < "$out/changed-files.txt")" -eq 9
git -c user.name='SolidCraft validation' -c user.email='validation@example.invalid' commit -m 'T329 reproduce exact T328 tested tree for grading only'
test "$(git rev-parse HEAD^{tree})" = "$TESTED_TREE"
test -z "$(git status --porcelain --untracked-files=no)"
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
cp "$input/junit.xml" "$out/junit.xml"
python3 -I - "$out/junit.xml" <<'PY'
import json,pathlib,sys,xml.etree.ElementTree as ET
p=pathlib.Path(sys.argv[1])
modules=("drawing_workspace","drawing_sheet_page","drawing_attention_card","drawing_dimension_status","drawing_dimension_repair","drawing_repair_ui","drawing_status_engine","drawing_status_controller")
required={
 "drawing_workspace::tests::the_drawing_picker_opens_another_drawing_and_makes_a_new_one",
 "drawing_workspace::tests::drawing_status_refresh_key_tracks_scene_progress_and_drawing_edits",
 "drawing_workspace::tests::attention_update_releases_deferred_drawing_without_adding_undo",
 "drawing_workspace::repair_through_the_browser::repair_lost_bore_through_visible_buttons_review_confirm_and_undo",
 "drawing_dimension_status::w23a_engine_integration_tests::w23a_deleted_bore_is_reported_by_real_engine_and_ui_adapter",
 "drawing_repair_ui::tests::slots_follow_dimension_kind_without_guessing",
 "drawing_repair_ui::tests::candidate_types_match_every_supported_dimension_slot",
 "drawing_repair_ui::tests::slot_labels_describe_the_geometry_and_numbered_targets",
 "drawing_dimension_repair::tests::set_repair_sends_origin_by_name_and_targets_by_index",
 "drawing_status_controller::tests::locations_are_mapped_by_id_for_current_and_affected_dimensions",
 "drawing_status_engine::tests::explicit_update_uses_the_host_command_and_propagates_errors",
 "drawing_status_engine::tests::failed_refresh_does_not_keep_a_previous_snapshot",
}
active={}
for suite in ET.parse(p).getroot().iter("testsuite"):
    for c in suite.findall("testcase"):
        if c.find("skipped") is not None: continue
        name=c.attrib["name"]
        assert suite.attrib["name"]=="solidcraft-ui-egui", suite.attrib
        assert name.split("::")[0] in modules and name not in active,name
        active[name]=not any(c.find(k) is not None for k in ("failure","error"))
summary={"executed":len(active),"passed":sum(active.values()),"failed":[n for n,ok in active.items() if not ok],"missing_required":sorted(required-set(active)),"required":sorted(required)}
(p.parent/"junit-summary.json").write_text(json.dumps(summary,indent=2)+"\n")
print(json.dumps(summary,indent=2))
assert required<=set(active),summary
assert all(active.values()),summary
PY

cmp "$input/junit-summary.json" "$out/junit-summary.json"
jq -e '.executed == 169 and .passed == 169 and .failed == [] and .missing_required == [] and (.required | length) == 12' "$out/junit-summary.json"
# The pinned version accepts --junit, but not --nextest-exit.
# Preserve Nextest's original exit code separately, as checked above.
cargo xtask known-failing --junit "$out/junit.xml" 2>&1 | tee "$out/known-failing.log"
cmp "$input/junit.xml" "$out/junit.xml"
test "$(git rev-parse HEAD^{tree})" = "$TESTED_TREE"
test -z "$(git status --porcelain --untracked-files=no)"
printf '%s\n' 'PASS: original T328 169/169 native tests and 12/12 required tests verified, official pinned-version known-failing grading passed. No native test rebuild or rerun; T329 is grading only.' > "$out/result.txt"
