#!/usr/bin/env python3
"""Validate the exact patch and reject deliberately corrupted written recipes."""
import copy
import json
import pathlib
import subprocess
import sys

src, bundle, out = map(pathlib.Path, sys.argv[1:4])
b = json.loads(bundle.read_text())
assert b["base"] == "624b3c70728a6f4b1f2ec11cd4f2ddc2d3c9eed0"
expected = sorted([
 "crates/engine/src/cmd/drawing_balloon_tests.rs",
 "tests/fixtures/w23-assembly-sheet/README.md",
 "tests/fixtures/w23-assembly-sheet/cases.json",
 "tests/fixtures/w23-assembly-sheet/validate.py",
])
assert sorted(f["path"] for f in b["files"]) == expected
for f in b["files"]:
    p = src / f["path"]
    blob = subprocess.check_output(["git","hash-object",str(p)], text=True).strip()
    assert blob == f["base_blob"], (p, blob)
    p.write_bytes(f["content"].encode("utf-8"))
(out/"expected-files.txt").write_text("\n".join(expected)+"\n")

inputs = src/"tests/fixtures/w23-assembly-sheet"
fixture = inputs/"cases.json"
raw = fixture.read_bytes()
data = json.loads(raw)
validator = inputs/"validate.py"
def run():
    return subprocess.run([sys.executable,"-I",str(validator)], cwd=src, text=True, capture_output=True)
ok=run()
(out/"validator.log").write_text(ok.stdout+ok.stderr)
assert ok.returncode == 0 and "STATIC CONTRACT PASS" in ok.stdout, ok.stderr
def step(d, i, command):
    return next(s for s in d["cases"][i]["steps"] if s.get("do")==command)
def delete_step(d,i,command):
    d["cases"][i]["steps"].remove(step(d,i,command))
def wrong_status(d, check, balloon):
    d["cases"][1]["expect"][check][balloon]["status"]="lost"
def combined(d):
    d["cases"][3]["steps"][1].pop("after")
def wrong_item(d):
    d["cases"][1]["expect"]["both_ok"]["second_balloon"].pop("item")
def wrong_tag(d):
    step(d,2,"drawing.revision.tag.add")["params"]["row"]={"ref":"revision_1"}
def wrong_occ(d):
    step(d,0,"selection.delete")["params"]["occurrences"]=[{"ref":"plate"}]
def missing_reopen(d):
    step(d,0,"drawing.open").pop("params")
def missing_view(d):
    step(d,1,"drawing.balloon.add")["params"].pop("view")
def wrong_revision(d):
    step(d,2,"drawing.revision.delete")["params"]["row"]={"ref":"revision_1"}
def literal_occurrence(d):
    step(d,0,"selection.delete")["params"]["occurrences"]=["second_holder"]
def wrong_path(d):
    step(d,1,"drawing.balloon.add")["params"]["edge"]["path"]=[{"ref":"second_holder"},{"ref":"block"}]
def wrong_move(d):
    step(d,2,"occurrence.move")["params"]["occurrence"]={"ref":"first_holder"}
def uncaptured(d):
    step(d,0,"drawing.create").pop("capture")
mutations=[
 ("literal-occurrence",literal_occurrence,"delete the second holder"),
 ("wrong-occurrence",wrong_occ,"delete the second holder"),
 ("missing-reopen-id",missing_reopen,"reopen the captured drawing ID"),
 ("missing-view-id",missing_view,"balloon names the captured view"),
 ("wrong-balloon-path",wrong_path,"balloon path binds its own holder"),
 ("wrong-revision-id",wrong_revision,"delete the captured second row"),
 ("wrong-tag-id",wrong_tag,"tag the captured third row"),
 ("second-drawing-in-combined",combined,"one drawing with parts list"),
 ("live-balloon-marked-lost",lambda d:wrong_status(d,"both_ok","second_balloon"),"must be ok"),
 ("phantom-balloon-marked-lost",lambda d:wrong_status(d,"holder_phantom","first_balloon"),"must be ok"),
 ("missing-item",wrong_item,"explicit item"),
 ("missing-revision-delete",lambda d:delete_step(d,2,"drawing.revision.delete"),"delete the captured second row"),
 ("wrong-move-target",wrong_move,"move the second holder"),
 ("missing-capture",uncaptured,"must capture"),
 ("missing-holder-delete",lambda d:delete_step(d,0,"selection.delete"),"exactly the second holder is deleted"),
]
results=[]
try:
    for label, mutate, reason in mutations:
        d=copy.deepcopy(data)
        mutate(d)
        fixture.write_text(json.dumps(d,ensure_ascii=False,indent=2)+"\n",encoding="utf-8")
        r=run()
        results.append({"case":label,"exit":r.returncode,"expected_reason":reason,"stderr":r.stderr})
        assert r.returncode != 0 and reason in r.stderr, (label,r.stdout,r.stderr)
finally:
    fixture.write_bytes(raw)
(out/"negative-tests.json").write_text(json.dumps(results,indent=2)+"\n")
assert run().returncode == 0
print(f"PASS: valid contract and {len(results)}/{len(mutations)} deliberate faults rejected for the expected reasons")
