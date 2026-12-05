#!/usr/bin/env python3
"""Minimal W23 test-only layout correction from T320, against the exact T317 checkout."""
import json
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
fixture = root / "tests/fixtures/w23-assembly-sheet"
rust = root / "crates/engine/src/cmd/drawing_table_tests.rs"

def once(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old, new, 1)

# Explicit columns exactly as the T320 rendered record; omit true, the serde default.
columns = []
for name, heading, align in [
    ("item", "ITEM", "centre"), ("quantity", "QTY", "centre"),
    ("part_number", "PART NO.", "left"), ("name", "NAME", "left"),
    ("description", "DESCRIPTION", "left"), ("material", "MATERIAL", "left"),
    ("mass", "MASS", "right"), ("ballooned", "BALLOONED", "centre"),
]:
    c = {"name": name, "heading": heading,
         "content": [{"field": {"source": "row", "key": name,
                                "format": {"decimals": None, "unit": None}}}],
         "width_mm": None, "align": align}
    if name == "ballooned":
        c["printed"] = False
    columns.append(c)
p = fixture / "cases.json"
s = p.read_text()
s = once(s, '"place": {"at": [330, 60]}',
         '"place": {"at": [330, 250]}, "columns": ' + json.dumps(columns, separators=(", ", ": ")))
s = once(s, "the parts list's default columns; these recipes check item, part number, description and quantity",
         "the default columns plus a printed PART NO. column; these recipes check item, part number, description and quantity")
# The exported lost balloon has no label/leader; the desktop color is not a tested requirement.
s = once(s, '"shown_as": "lost (pink)"', '"shown_as": "lost (empty circle in the sheet export)"')
c = json.loads(s)
recipe = next(x for x in c["cases"] if x["id"] == "W23-AS-03")
step = next(x for x in recipe["steps"] if x.get("do") == "drawing.table.add")
assert step["params"]["set"]["columns"] == columns
assert step["params"]["set"]["place"]["at"] == [330, 250]
p.write_text(s)

s = rust.read_text()
marker = "/// Check the fixture's hand-counted fields and the actual words placed in their cells."
helper = '''/// Use the same first-level parts list layout as the on-sheet AS-03 recipe.
fn w23_add_parts_list(s: &mut Session, sheet: Value) -> Value {
    let contract: Value = serde_json::from_str(include_str!("../../../../tests/fixtures/w23-assembly-sheet/cases.json")).unwrap();
    let recipe = contract["cases"].as_array().unwrap().iter().find(|c| c["id"] == "W23-AS-03").unwrap();
    let step = recipe["steps"].as_array().unwrap().iter().find(|c| c["do"] == "drawing.table.add").unwrap();
    let mut params = step["params"].clone();
    params["sheet"] = sheet;
    run(s, ADD, params)
}

'''
s = once(s, marker, helper + marker)
s = once(s, "/// The default columns do not print the part number, but the row still carries it.",
         "/// The W23 parts list explicitly prints its part-number column.")
s = once(s, '&["item", "quantity", "name", "description", "material", "mass"]',
         '&["item", "quantity", "part_number", "name", "description", "material", "mass"]')
# Both existing W23 drawing-table tests must use the exact same fixture.
pattern = r'run\(\s*&mut s,\s*ADD,\s*json!\(\{"sheet": ("Sheet 1"|sheet), "kind": "parts_list", "set": \{"list": \{"levels": "top"\}, "place": \{"at": \[330\.0, 60\.0\]\}\}\}\)\s*,?\s*\)'
s, n = re.subn(pattern, lambda m: 'w23_add_parts_list(&mut s, json!(' + m[1] + '))', s)
assert n == 2, n
s = once(s, "placed at (330, 60)", "placed at (330, 250)")
rust.write_text(s)
p = fixture / "README.md"
s = p.read_text()
s = once(s, "placed at (330, 60)", "placed at (330, 250) with PART NO. printed")
s = once(s, "its balloon is lost (pink) and its row not found", "its balloon is lost (an empty circle in the sheet export) and its row not found")
# Static contract remains static, actual execution reported separately.
p.write_text(s)
