#!/usr/bin/env python3
import json,pathlib,re,sys,tomllib
src,h,out=map(pathlib.Path,sys.argv[1:])
ui=src/"crates/ui-egui/src"
def read(name): return (ui/name).read_text()
def region(s,first,last):
    a=s.index(first)
    return s[a:s.index(last,a)]
def test(s,name):
    m=re.search(r"(?m)^    #\[test\]\n    fn "+name+r"\(\) \{",s)
    assert m, name
    return s[m.start():s.index("\n    }",m.end())+6]
status=read("drawing_dimension_status.rs").split("#[cfg(test)]\nmod w23a_engine_integration_tests")[0]
controller=read("drawing_status_controller.rs")
card=read("drawing_attention_card.rs").replace("use crate::ui_kit;\n","")
card=card[:card.index("/// Draw a status card only")]+card[card.index("#[cfg(test)]"):]
engine=read("drawing_status_engine.rs")
update=region(engine,"/// Use the host command path", "#[cfg(test)]")
update="use serde_json::{Value,json};\n"+update+"\n#[cfg(test)]\nmod tests {\nuse super::*;\n"+test(engine,"explicit_update_uses_the_host_command_and_propagates_errors")+"\n}\n"
ws=read("drawing_workspace.rs")
key=region(ws,"/// In addition to the model revision","#[derive(Default)]\npub struct State")
key+="\n#[cfg(test)]\nmod tests {\n"+test(ws,"drawing_status_refresh_key_tracks_scene_progress_and_drawing_edits")+"\n}\n"
sources={"drawing_dimension_status.rs":status,"drawing_status_controller.rs":controller,"drawing_attention_card.rs":card,"update.rs":update,"frame_key.rs":key}
for name,source in sources.items():
    (h/"src"/name).write_text(source)
    (out/("harness-"+name)).write_text(source)
(h/"src/lib.rs").write_text("#![allow(dead_code)]\n"+"\n".join("mod "+pathlib.Path(n).stem+";" for n in sources)+"\n")
assert engine.count('session.execute("drawing.status"')==1
assert "drawing.dimension.inspect" not in engine
assert "dimension.view" in engine and "view.sheet" in engine
browser=read("drawing_workspace/browser.rs")
assert "super::update_from_attention(app)" in browser
assert 'super::panels::pending(ui, solidcraft_ui_text::tr_label("Update"))' not in browser
assert 'super::panels::pending(ui, solidcraft_ui_text::tr_label("Check Drawing"))' in browser
assert "request_update(|id, params| app.run(id, params))" in ws
assert "key.repair_context_changed" in ws
assert read("drawing_repair_ui.rs").count('run("drawing.dimension.inspect"')==1
lock=tomllib.loads((src/"Cargo.lock").read_text())
versions={p["version"] for p in lock["package"] if p["name"]=="serde_json"}
assert len(versions)==1
(h/"Cargo.toml").write_text('[package]\nname="drawing-status-harness"\nversion="0.0.0"\nedition="2024"\n[workspace]\n[dependencies]\nserde_json={version="='+versions.pop()+'",features=["float_roundtrip"]}\nsolidcraft-ui-text={path='+json.dumps(str(src/"crates/ui-text"))+'}\n')
(h/"Cargo.lock").write_bytes((src/"Cargo.lock").read_bytes())
(out/"wiring.txt").write_text("PASS: one status command, no bulk inspect, explicit app.run update, scene/context guard, single on-demand repair inspect, panel design unchanged\n")
