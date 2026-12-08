fn w23_open_sheet_automatic_and_deferred_updates() {
    for deferred in [false, true] {
    let (mut s, named) = crate::tests::w23_assembly_sheet();
    let first = named["first_holder"];
    let second = named["second_holder"];
    let block = named["block"];
    let exec = |s: &mut Session, id: &str, p: Value| s.execute(id, &p).unwrap_or_else(|e| panic!("{id} {p}: {e}"));
    exec(&mut s, "assembly.bom.renumber", json!({"levels": "top"}));
    let created = exec(&mut s, "drawing.create", json!({}));
    assert_eq!(created["sheets"][0]["size_mm"], json!([594.0, 420.0]));
    let open = s.open_drawing;
    assert!(open.is_some());
    let sheet = sheet_of(&s);
    let top = exec(&mut s, "drawing.view.base", json!({"sheet": sheet, "view": "top", "scale": "1:2", "position_mm": [150, 150]}))["view"].clone();
    let list = id_of(&w23_add_parts_list(&mut s, json!(sheet)));
    let balloons = [(first, [50.0, 10.0, 40.0], [0.0, 60.0]), (second, [50.0, 50.0, 40.0], [40.0, 60.0])].map(|(holder, point, at)| {
        let reply = exec(
            &mut s,
            "drawing.balloon.add",
            json!({"view": top, "edge": {"point": point, "path": [holder, block]}, "at": at, "parts_list": ids::encode(list)}),
        );
        assert_eq!((&reply["status"], &reply["occurrence"]), (&json!("ok"), &json!([holder, block])), "{reply}");
        reply["balloon"].as_str().unwrap().to_owned()
    });
    assert_ne!(balloons[0], balloons[1]);
    let counts = |holders: &str| [["1", "BP-100", "1"], ["2", "HL-300", holders], ["3", "SC-M6", "4"]].map(|row| row.map(String::from).to_vec());
    let inspect = |s: &mut Session, balloon: &str| exec(s, "drawing.balloon.inspect", json!({"balloon": balloon}));
    let check_sheet = |s: &mut Session, holders: &str, lost: bool| {
        assert_eq!(s.open_drawing, open);
        w23_assert_table_on_paper(s, list, &["item", "part_number", "quantity"], &counts(holders));
        let scene = exec(s, "drawing.scene", json!({"sheet": sheet}));
        for (i, balloon) in balloons.iter().enumerate() {
            let removed = lost && i == 1;
            let info = inspect(s, balloon);
            let word = scene["balloons"].as_array().unwrap().iter().find(|b| b["balloon"] == json!(balloon)).unwrap();
            let id = ids::decode(balloon).unwrap();
            let group = scene["scene"]["groups"].as_array().unwrap().iter().find(|g| g["object"] == json!(id)).unwrap();
            assert_eq!(info["occurrence"], json!([if i == 0 { first } else { second }, block]));
            assert_eq!(info["status"], if removed { "lost" } else { "ok" });
            assert_eq!(info["row_status"], if removed { "not_found" } else { "ok" });
            assert_eq!((&word["status"], &word["row_status"], &word["drawn"]), (&info["status"], &info["row_status"], &json!(true)));
            assert_eq!(group["kind"], "balloon");
            let items = group["items"].as_array().unwrap();
            let text = items.iter().filter(|item| item["kind"] == "text").collect::<Vec<_>>();
            let fills = items.iter().filter(|item| item["kind"] == "fill").count();
            if removed {
                assert!(text.is_empty() && fills == 0, "{group}");
                assert!(items.iter().any(|item| item["kind"] == "stroke" && item["closed"] == true), "{group}");
            } else {
                assert_eq!((&info["item"], &word["item"]), (&json!("2"), &json!("2")));
                assert_eq!(info["parts_list"], json!(ids::encode(list)));
                assert_eq!(text.len(), 1);
                assert_eq!(text[0]["text"], "2");
                assert_eq!(fills, 1);
            }
        }
        assert_eq!(s.drawing("test").unwrap().balloons.len(), 2);
    };
    exec(&mut s, "drawing.set", json!({"updates": if deferred {"deferred"} else {"automatic"}}));
    exec(&mut s, "drawing.update", json!({}));
    check_sheet(&mut s, "2", false);
    let before = inspect(&mut s, &balloons[1])["record"].clone();
    exec(&mut s, "selection.delete", json!({"occurrences": [second]}));
    assert_eq!(s.open_drawing, open, "the model edit must not close the sheet");
    let status = exec(&mut s, "drawing.status", json!({}));
    assert!(status["waiting"].as_u64().unwrap() > 0, "{status}");
    if deferred {
        let held = exec(&mut s, "drawing.scene", json!({"sheet": sheet}));
        assert!(held["out_of_date"].as_array().unwrap().contains(&top), "{held}");
        exec(&mut s, "drawing.update", json!({}));
    }
    check_sheet(&mut s, "1", true);
    assert_eq!(inspect(&mut s, &balloons[1])["record"], before, "the lost balloon keeps its original reference");
    }
}

#[test]
fn w23_open_sheet_tables_balloons_and_dimensions() {
    for deferred in [false, true] {
    let (mut s, named) = crate::tests::w23_assembly_sheet();
    let first = named["first_holder"];
    let second = named["second_holder"];
    let block = named["block"];
    let exec = |s: &mut Session, id: &str, p: Value| s.execute(id, &p).unwrap_or_else(|e| panic!("{id} {p}: {e}"));
    exec(&mut s, "assembly.bom.renumber", json!({"levels": "top"}));
    let created = exec(&mut s, "drawing.create", json!({}));
    assert_eq!(created["sheets"][0]["size_mm"], json!([594.0, 420.0]));
    let open = s.open_drawing;
    assert!(open.is_some());
    let sheet = sheet_of(&s);
    let top = exec(&mut s, "drawing.view.base", json!({"sheet": sheet, "view": "top", "scale": "1:2", "position_mm": [150, 150]}))["view"].clone();
    let list = id_of(&w23_add_parts_list(&mut s, json!(sheet)));
    let balloons = [(first, [50.0, 10.0, 40.0], [0.0, 60.0]), (second, [50.0, 50.0, 40.0], [40.0, 60.0])].map(|(holder, point, at)| {
        let reply = exec(
            &mut s,
            "drawing.balloon.add",
            json!({"view": top, "edge": {"point": point, "path": [holder, block]}, "at": at, "parts_list": ids::encode(list)}),
        );
        assert_eq!((&reply["status"], &reply["occurrence"]), (&json!("ok"), &json!([holder, block])), "{reply}");
        reply["balloon"].as_str().unwrap().to_owned()
    });
    assert_ne!(balloons[0], balloons[1]);
    let dims = [(first, [50.0, 10.0, 40.0]), (second, [50.0, 50.0, 40.0])].map(|(holder, point)| {
        let reply = exec(&mut s, "drawing.dimension.add", json!({"view": top, "kind": {"length": {"edge": {"point": point, "path": [holder, block]}}}}));
        assert_eq!(reply["status"], "ok", "{reply}");
        reply
    });
    assert_ne!(dims[0]["dimension"], dims[1]["dimension"]);
    let check_dims = |s: &mut Session, lost: bool| {
        for (i, dim) in dims.iter().enumerate() {
            let read = exec(s, "drawing.dimension.inspect", json!({"dimension": dim["dimension"]}));
            assert_eq!(read["status"], if lost && i == 1 {"lost"} else {"ok"}, "{read}");
            assert_eq!(read["record"], dim["record"]);
            if !lost || i == 0 {
                assert_eq!(read["value"], dim["value"]);
            }
        }
    };
    let counts = |holders: &str| [["1", "BP-100", "1"], ["2", "HL-300", holders], ["3", "SC-M6", "4"]].map(|row| row.map(String::from).to_vec());
    let inspect = |s: &mut Session, balloon: &str| exec(s, "drawing.balloon.inspect", json!({"balloon": balloon}));
    let check_sheet = |s: &mut Session, holders: &str, lost: bool| {
        assert_eq!(s.open_drawing, open);
        w23_assert_table_on_paper(s, list, &["item", "part_number", "quantity"], &counts(holders));
        let scene = exec(s, "drawing.scene", json!({"sheet": sheet}));
        for (i, balloon) in balloons.iter().enumerate() {
            let removed = lost && i == 1;
            let info = inspect(s, balloon);
            let word = scene["balloons"].as_array().unwrap().iter().find(|b| b["balloon"] == json!(balloon)).unwrap();
            let id = ids::decode(balloon).unwrap();
            let group = scene["scene"]["groups"].as_array().unwrap().iter().find(|g| g["object"] == json!(id)).unwrap();
            assert_eq!(info["occurrence"], json!([if i == 0 { first } else { second }, block]));
            assert_eq!(info["status"], if removed { "lost" } else { "ok" });
            assert_eq!(info["row_status"], if removed { "not_found" } else { "ok" });
            assert_eq!((&word["status"], &word["row_status"], &word["drawn"]), (&info["status"], &info["row_status"], &json!(true)));
            assert_eq!(group["kind"], "balloon");
            let items = group["items"].as_array().unwrap();
            let text = items.iter().filter(|item| item["kind"] == "text").collect::<Vec<_>>();
            let fills = items.iter().filter(|item| item["kind"] == "fill").count();
            if removed {
                assert!(text.is_empty() && fills == 0, "{group}");
                assert!(items.iter().any(|item| item["kind"] == "stroke" && item["closed"] == true), "{group}");
            } else {
                assert_eq!((&info["item"], &word["item"]), (&json!("2"), &json!("2")));
                assert_eq!(info["parts_list"], json!(ids::encode(list)));
                assert_eq!(text.len(), 1);
                assert_eq!(text[0]["text"], "2");
                assert_eq!(fills, 1);
            }
        }
        assert_eq!(s.drawing("test").unwrap().balloons.len(), 2);
    };
    exec(&mut s, "drawing.set", json!({"updates": if deferred {"deferred"} else {"automatic"}}));
    exec(&mut s, "drawing.update", json!({}));
    check_sheet(&mut s, "2", false);
    check_dims(&mut s, false);
    let before = inspect(&mut s, &balloons[1])["record"].clone();
    exec(&mut s, "selection.delete", json!({"occurrences": [second]}));
    assert_eq!(s.open_drawing, open, "the model edit must not close the sheet");
    let status = exec(&mut s, "drawing.status", json!({}));
    assert!(status["waiting"].as_u64().unwrap() > 0, "{status}");
    if deferred {
        let held = exec(&mut s, "drawing.scene", json!({"sheet": sheet}));
        assert!(held["out_of_date"].as_array().unwrap().contains(&top), "{held}");
        exec(&mut s, "drawing.update", json!({}));
    }
    check_sheet(&mut s, "1", true);
    check_dims(&mut s, true);
    assert_eq!(inspect(&mut s, &balloons[1])["record"], before, "the lost balloon keeps its original reference");
    }
}

#[test]
fn w23_repair_refuses_missing_occurrence_and_preserves_sheet() {
    for deferred in [false, true] {
    let (mut s, named) = crate::tests::w23_assembly_sheet();
    let first = named["first_holder"];
    let second = named["second_holder"];
    let block = named["block"];
    let exec = |s: &mut Session, id: &str, p: Value| s.execute(id, &p).unwrap_or_else(|e| panic!("{id} {p}: {e}"));
    exec(&mut s, "assembly.bom.renumber", json!({"levels": "top"}));
    let created = exec(&mut s, "drawing.create", json!({}));
    assert_eq!(created["sheets"][0]["size_mm"], json!([594.0, 420.0]));
    let open = s.open_drawing;
    assert!(open.is_some());
    let sheet = sheet_of(&s);
    let top = exec(&mut s, "drawing.view.base", json!({"sheet": sheet, "view": "top", "scale": "1:2", "position_mm": [150, 150]}))["view"].clone();
    let list = id_of(&w23_add_parts_list(&mut s, json!(sheet)));
    let balloons = [(first, [50.0, 10.0, 40.0], [0.0, 60.0]), (second, [50.0, 50.0, 40.0], [40.0, 60.0])].map(|(holder, point, at)| {
        let reply = exec(
            &mut s,
            "drawing.balloon.add",
            json!({"view": top, "edge": {"point": point, "path": [holder, block]}, "at": at, "parts_list": ids::encode(list)}),
        );
        assert_eq!((&reply["status"], &reply["occurrence"]), (&json!("ok"), &json!([holder, block])), "{reply}");
        reply["balloon"].as_str().unwrap().to_owned()
    });
    assert_ne!(balloons[0], balloons[1]);
    let dims = [(first, [50.0, 10.0, 40.0]), (second, [50.0, 50.0, 40.0])].map(|(holder, point)| {
        let reply = exec(&mut s, "drawing.dimension.add", json!({"view": top, "kind": {"length": {"edge": {"point": point, "path": [holder, block]}}}}));
        assert_eq!(reply["status"], "ok", "{reply}");
        reply
    });
    assert_ne!(dims[0]["dimension"], dims[1]["dimension"]);
    let check_dims = |s: &mut Session, lost: bool| {
        for (i, dim) in dims.iter().enumerate() {
            let read = exec(s, "drawing.dimension.inspect", json!({"dimension": dim["dimension"]}));
            assert_eq!(read["status"], if lost && i == 1 {"lost"} else {"ok"}, "{read}");
            assert_eq!(read["record"], dim["record"]);
            if !lost || i == 0 {
                assert_eq!(read["value"], dim["value"]);
            }
        }
    };
    let counts = |holders: &str| [["1", "BP-100", "1"], ["2", "HL-300", holders], ["3", "SC-M6", "4"]].map(|row| row.map(String::from).to_vec());
    let inspect = |s: &mut Session, balloon: &str| exec(s, "drawing.balloon.inspect", json!({"balloon": balloon}));
    let check_sheet = |s: &mut Session, holders: &str, lost: bool| {
        assert_eq!(s.open_drawing, open);
        w23_assert_table_on_paper(s, list, &["item", "part_number", "quantity"], &counts(holders));
        let scene = exec(s, "drawing.scene", json!({"sheet": sheet}));
        for (i, balloon) in balloons.iter().enumerate() {
            let removed = lost && i == 1;
            let info = inspect(s, balloon);
            let word = scene["balloons"].as_array().unwrap().iter().find(|b| b["balloon"] == json!(balloon)).unwrap();
            let id = ids::decode(balloon).unwrap();
            let group = scene["scene"]["groups"].as_array().unwrap().iter().find(|g| g["object"] == json!(id)).unwrap();
            assert_eq!(info["occurrence"], json!([if i == 0 { first } else { second }, block]));
            assert_eq!(info["status"], if removed { "lost" } else { "ok" });
            assert_eq!(info["row_status"], if removed { "not_found" } else { "ok" });
            assert_eq!((&word["status"], &word["row_status"], &word["drawn"]), (&info["status"], &info["row_status"], &json!(true)));
            assert_eq!(group["kind"], "balloon");
            let items = group["items"].as_array().unwrap();
            let text = items.iter().filter(|item| item["kind"] == "text").collect::<Vec<_>>();
            let fills = items.iter().filter(|item| item["kind"] == "fill").count();
            if removed {
                assert!(text.is_empty() && fills == 0, "{group}");
                assert!(items.iter().any(|item| item["kind"] == "stroke" && item["closed"] == true), "{group}");
            } else {
                assert_eq!((&info["item"], &word["item"]), (&json!("2"), &json!("2")));
                assert_eq!(info["parts_list"], json!(ids::encode(list)));
                assert_eq!(text.len(), 1);
                assert_eq!(text[0]["text"], "2");
                assert_eq!(fills, 1);
            }
        }
        assert_eq!(s.drawing("test").unwrap().balloons.len(), 2);
    };
    exec(&mut s, "drawing.set", json!({"updates": if deferred {"deferred"} else {"automatic"}}));
    exec(&mut s, "drawing.update", json!({}));
    check_sheet(&mut s, "2", false);
    check_dims(&mut s, false);
    let before = inspect(&mut s, &balloons[1])["record"].clone();
    exec(&mut s, "selection.delete", json!({"occurrences": [second]}));
    assert_eq!(s.open_drawing, open, "the model edit must not close the sheet");
    let status = exec(&mut s, "drawing.status", json!({}));
    assert!(status["waiting"].as_u64().unwrap() > 0, "{status}");
    if deferred {
        let held = exec(&mut s, "drawing.scene", json!({"sheet": sheet}));
        assert!(held["out_of_date"].as_array().unwrap().contains(&top), "{held}");
        exec(&mut s, "drawing.update", json!({}));
    }
    check_sheet(&mut s, "1", true);
    check_dims(&mut s, true);
    let saved = s.drawing("test").unwrap().to_json().unwrap();
    let undo_steps = s.undo.len();
    for dim in &dims {
        let p = json!({"dimension": dim["dimension"], "slot": "edge", "pick": {"edge": [50.0, 10.0, 40.0]}});
        assert!(s.execute("drawing.dimension.repair", &p).is_err(), "repair must not silently retarget an occurrence");
        assert_eq!(s.drawing("test").unwrap().to_json().unwrap(), saved);
        assert_eq!(s.undo.len(), undo_steps);
    }
    check_sheet(&mut s, "1", true);
    check_dims(&mut s, true);
    assert_eq!(inspect(&mut s, &balloons[1])["record"], before, "the lost balloon keeps its original reference");
    }
}

#[test]
fn w23_repair_edge_inside_surviving_occurrence() {
    let (mut s, _) = crate::tests::w23_assembly_sheet();
    let exec = |s: &mut Session, id: &str, p: Value| s.execute(id, &p).unwrap_or_else(|e| panic!("{id} {p}: {e}"));
    let occurrence = exec(&mut s, "component.create", json!({"name": "RepairCoupon"}))["occurrence"].clone();
    exec(&mut s, "solid.box", json!({"length": 80, "width": 40, "height": 30, "corner": [300, 0, 0], "body_name": "RepairCoupon", "operation": "new"}));
    exec(&mut s, "component.activate", json!({"component": "root"}));
    exec(&mut s, "drawing.create", json!({}));
    let sheet = sheet_of(&s);
    let drawing = ids::encode(s.drawing("test").unwrap().id);
    let view = exec(&mut s, "drawing.view.base", json!({"sheet": sheet, "view": "front", "scale": "1:2", "position_mm": [150, 150]}))["view"].clone();
    let added = exec(&mut s, "drawing.dimension.add", json!({"view": view, "kind": {"length": {"edge": {"point": [340, 0, 30], "path": [occurrence]}}}, "offset_mm": -12.5}));
    assert_eq!(added["status"], "ok", "{added}");
    assert_eq!(added["value"], json!(80.0));
    exec(&mut s, "drawing.close", json!({}));
    exec(&mut s, "component.activate", json!({"component": "RepairCoupon"}));
    exec(&mut s, "solid.fillet", json!({"body": "RepairCoupon", "radius": 5, "edges": [[340, 0, 30]]}));
    exec(&mut s, "component.activate", json!({"component": "root"}));
    exec(&mut s, "drawing.open", json!({"drawing": drawing}));
    let id = added["dimension"].clone();
    let lost = exec(&mut s, "drawing.dimension.inspect", json!({"dimension": id}));
    assert_eq!(lost["status"], "lost", "{lost}");
    let steps = s.undo.len();
    let repaired = exec(&mut s, "drawing.dimension.repair", json!({"dimension": id, "slot": "edge", "pick": {"edge": [340, 0, 25]}}));
    assert_eq!(repaired["status"], "ok", "{repaired}");
    assert_eq!(repaired["value"], json!(80.0));
    assert_eq!(repaired["dimension"], id);
    assert_eq!(repaired["view"], view);
    assert_eq!(s.undo.len(), steps + 1);
    let mut expected = lost["record"].clone();
    let name = repaired["record"]["kind"]["length"]["edge"]["name"].clone();
    assert_ne!(expected["kind"]["length"]["edge"]["name"], name);
    expected["kind"]["length"]["edge"]["name"] = name;
    assert_eq!(repaired["record"], expected);
}

#[test]
fn w23_repair_undo_redo_preserves_occurrence() {
    let (mut s, _) = crate::tests::w23_assembly_sheet();
    let exec = |s: &mut Session, id: &str, p: Value| s.execute(id, &p).unwrap_or_else(|e| panic!("{id} {p}: {e}"));
    let occurrence = exec(&mut s, "component.create", json!({"name": "RepairCoupon"}))["occurrence"].clone();
    exec(&mut s, "solid.box", json!({"length": 80, "width": 40, "height": 30, "corner": [300, 0, 0], "body_name": "RepairCoupon", "operation": "new"}));
    exec(&mut s, "component.activate", json!({"component": "root"}));
    exec(&mut s, "drawing.create", json!({}));
    let sheet = sheet_of(&s);
    let drawing = ids::encode(s.drawing("test").unwrap().id);
    let view = exec(&mut s, "drawing.view.base", json!({"sheet": sheet, "view": "front", "scale": "1:2", "position_mm": [150, 150]}))["view"].clone();
    let added = exec(&mut s, "drawing.dimension.add", json!({"view": view, "kind": {"length": {"edge": {"point": [340, 0, 30], "path": [occurrence]}}}, "offset_mm": -12.5}));
    assert_eq!(added["status"], "ok", "{added}");
    assert_eq!(added["value"], json!(80.0));
    exec(&mut s, "drawing.close", json!({}));
    exec(&mut s, "component.activate", json!({"component": "RepairCoupon"}));
    exec(&mut s, "solid.fillet", json!({"body": "RepairCoupon", "radius": 5, "edges": [[340, 0, 30]]}));
    exec(&mut s, "component.activate", json!({"component": "root"}));
    exec(&mut s, "drawing.open", json!({"drawing": drawing}));
    let id = added["dimension"].clone();
    let lost = exec(&mut s, "drawing.dimension.inspect", json!({"dimension": id}));
    assert_eq!(lost["status"], "lost", "{lost}");
    let before = s.drawing("test").unwrap().to_json().unwrap();
    let steps = s.undo.len();
    let repaired = exec(&mut s, "drawing.dimension.repair", json!({"dimension": id, "slot": "edge", "pick": {"edge": [340, 0, 25]}}));
    assert_eq!(repaired["status"], "ok", "{repaired}");
    assert_eq!(repaired["value"], json!(80.0));
    assert_eq!(repaired["dimension"], id);
    assert_eq!(repaired["view"], view);
    assert_eq!(s.undo.len(), steps + 1);
    let mut expected = lost["record"].clone();
    let name = repaired["record"]["kind"]["length"]["edge"]["name"].clone();
    assert_ne!(expected["kind"]["length"]["edge"]["name"], name);
    expected["kind"]["length"]["edge"]["name"] = name;
    assert_eq!(repaired["record"], expected);
    let after = s.drawing("test").unwrap().to_json().unwrap();
    exec(&mut s, "edit.undo", json!({}));
    assert_eq!(s.drawing("test").unwrap().to_json().unwrap(), before);
    let undone = exec(&mut s, "drawing.dimension.inspect", json!({"dimension": id}));
    assert_eq!(undone["status"], "lost");
    assert_eq!(undone["record"], lost["record"]);
    exec(&mut s, "edit.redo", json!({}));
    assert_eq!(s.drawing("test").unwrap().to_json().unwrap(), after);
    let redone = exec(&mut s, "drawing.dimension.inspect", json!({"dimension": id}));
    assert_eq!(redone["status"], "ok");
    assert_eq!(redone["value"], json!(80.0));
    assert_eq!(redone["record"], repaired["record"]);
}

#[test]
fn w23_repaired_dimension_survives_save_reopen_and_svg_export() {
    let (mut s, _) = crate::tests::w23_assembly_sheet();
    // Keep the explicitly named design stable across the first Save As.
    s.doc_mut().name = "W23 Repair Roundtrip".into();
    s.user_named = true;
    let exec = |s: &mut Session, id: &str, p: Value| s.execute(id, &p).unwrap_or_else(|e| panic!("{id} {p}: {e}"));
    let occurrence = exec(&mut s, "component.create", json!({"name": "RepairCoupon"}))["occurrence"].clone();
    exec(&mut s, "solid.box", json!({"length": 80, "width": 40, "height": 30, "corner": [300, 0, 0], "body_name": "RepairCoupon", "operation": "new"}));
    exec(&mut s, "component.activate", json!({"component": "root"}));
    exec(&mut s, "drawing.create", json!({}));
    let sheet = sheet_of(&s);
    let drawing = ids::encode(s.drawing("test").unwrap().id);
    let view = exec(&mut s, "drawing.view.base", json!({"sheet": sheet, "view": "front", "scale": "1:2", "position_mm": [150, 150]}))["view"].clone();
    let added = exec(&mut s, "drawing.dimension.add", json!({"view": view, "kind": {"length": {"edge": {"point": [340, 0, 30], "path": [occurrence]}}}, "offset_mm": -12.5}));
    assert_eq!(added["status"], "ok", "{added}");
    assert_eq!(added["value"], json!(80.0));
    exec(&mut s, "drawing.close", json!({}));
    exec(&mut s, "component.activate", json!({"component": "RepairCoupon"}));
    exec(&mut s, "solid.fillet", json!({"body": "RepairCoupon", "radius": 5, "edges": [[340, 0, 30]]}));
    exec(&mut s, "component.activate", json!({"component": "root"}));
    exec(&mut s, "drawing.open", json!({"drawing": drawing}));
    let id = added["dimension"].clone();
    let lost = exec(&mut s, "drawing.dimension.inspect", json!({"dimension": id}));
    assert_eq!(lost["status"], "lost", "{lost}");
    let before = s.drawing("test").unwrap().to_json().unwrap();
    let steps = s.undo.len();
    let repaired = exec(&mut s, "drawing.dimension.repair", json!({"dimension": id, "slot": "edge", "pick": {"edge": [340, 0, 25]}}));
    assert_eq!(repaired["status"], "ok", "{repaired}");
    assert_eq!(repaired["value"], json!(80.0));
    assert_eq!(repaired["dimension"], id);
    assert_eq!(repaired["view"], view);
    assert_eq!(s.undo.len(), steps + 1);
    let mut expected = lost["record"].clone();
    let name = repaired["record"]["kind"]["length"]["edge"]["name"].clone();
    assert_ne!(expected["kind"]["length"]["edge"]["name"], name);
    expected["kind"]["length"]["edge"]["name"] = name;
    assert_eq!(repaired["record"], expected);
    let mut record: Value = serde_json::from_str(&s.drawing("test").unwrap().to_json().unwrap()).unwrap();
    assert!(record["dimensions"][0].get("last_good").is_none());
    assert_eq!(record["dimensions"][0]["id"], id);
    record["dimensions"][0]["last_good"] = json!(80.0);
    let mut saved_dimension = repaired["record"].clone();
    saved_dimension["last_good"] = json!(80.0);
    let svg = exec(&mut s, "drawing.export", json!({"sheet": sheet}))["svg"].as_str().unwrap().to_owned();
    assert!(svg.contains("<svg"));
    let drawing_id = s.drawing("test").unwrap().id;
    let mut opened = crate::drawing_scene::tests::reopened(&mut s, drawing_id, "repair-roundtrip.solidcraft");
    assert_eq!(s.doc.name, "W23 Repair Roundtrip");
    assert_eq!(opened.doc.name, s.doc.name);
    let actual: Value = serde_json::from_str(&opened.drawing("test").unwrap().to_json().unwrap()).unwrap();
    assert_eq!(actual, record, "saved drawing must preserve every field and persist last_good");
    let read = exec(&mut opened, "drawing.dimension.inspect", json!({"dimension": id}));
    assert_eq!(read["status"], "ok");
    assert_eq!(read["value"], json!(80.0));
    assert_eq!(read["record"], saved_dimension);
    assert_eq!(exec(&mut opened, "drawing.export", json!({"sheet": sheet}))["svg"], json!(svg));
}
