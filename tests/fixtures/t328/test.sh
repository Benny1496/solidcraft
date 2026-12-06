#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t328-results"
test "$(git rev-parse HEAD^{tree})" = "$TESTED_TREE"
test -z "$(git status --porcelain --untracked-files=no)"
junit="$CARGO_TARGET_DIR/nextest/ci/junit.xml"
if [ -e "$junit" ]; then
    test -f "$junit" && test ! -L "$junit"
    mv "$junit" "$out/previous-junit.xml"
fi
filter='package(=solidcraft-ui-egui) & test(/^drawing_(workspace|sheet_page|attention_card|dimension_status|dimension_repair|repair_ui|status_engine|status_controller)::/)'
printf '%s\n' "$filter" > "$out/test-filter.txt"
{ date -u; rustc -vV; cargo -V; cargo nextest --version; free -h; df -h .; echo "CARGO_BUILD_JOBS=$CARGO_BUILD_JOBS"; } > "$out/runtime.txt"
(while :; do { date -u; free -m; df -m .; cat /proc/pressure/{cpu,memory,io}; } >> "$out/resources.log"; sleep 60; done) &
monitor=$!
trap 'kill "$monitor" 2>/dev/null || true; wait "$monitor" 2>/dev/null || true' EXIT
set +e
xvfb-run -a -s '-screen 0 1280x720x24 +extension GLX -nolisten tcp' cargo nextest run -p solidcraft-ui-egui --lib --cargo-profile ci --locked --cargo-verbose --profile ci --ignore-default-filter --no-tests=fail --no-fail-fast --retries 0 --test-threads 2 -E "$filter" 2>&1 | tee "$out/nextest.log"
codes=("${PIPESTATUS[@]}")
set -e
printf '%s\n' "${codes[0]}" > "$out/nextest-exit.txt"
printf '%s\n' "${codes[1]}" > "$out/tee-exit.txt"
test "${codes[1]}" -eq 0
test "${codes[0]}" -eq 0 || test "${codes[0]}" -eq 100
test -s "$junit"
cp "$junit" "$out/junit.xml"
grep -Ec '^[[:space:]]*Fresh ' "$out/nextest.log" > "$out/fresh-count.txt" || true
grep -Ec '^[[:space:]]*Compiling ' "$out/nextest.log" > "$out/compiling-count.txt" || true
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
cargo xtask known-failing --junit "$out/junit.xml" --nextest-exit "${codes[0]}" 2>&1 | tee "$out/known-failing.log"
test "${codes[0]}" -eq 0
test "$(git rev-parse HEAD^{tree})" = "$TESTED_TREE"
test -z "$(git status --porcelain --untracked-files=no)"
printf '%s\n' 'PASS: affected native UI drawing test modules including M2 widget clicks, deferred update and record-based locations on exact T327 tree; no standalone desktop window or full CI run.' > "$out/result.txt"
