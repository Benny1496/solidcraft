#!/usr/bin/env python3
"""T320: render the corrected W23 test sheet with the verified T319 CLI.
No product modifications, no build, no desktop acceptance claim.
"""
import copy
import hashlib
import json
import pathlib
import subprocess
import sys
import xml.etree.ElementTree as ET

cli, inputs, out = map(lambda x: pathlib.Path(x).resolve(), sys.argv[1:4])
out.mkdir(parents=True, exist_ok=True)
assembly = json.loads((inputs / "assembly.json").read_text())
contract = json.loads((inputs / "cases.json").read_text())
recipes = {x["id"]: x for x in contract["cases"]}
checks = {}
alphabet = "0123456789abcdefghjkmnpqrstvwxyz"

def numeric_id(s):
    n = 0
    for ch in s:
        n = n * 32 + alphabet.index(ch)
    return n

class Session:
    def __init__(self, label):
        self.log = (out / (label + "-stderr.log")).open("w")
        self.trace = (out / (label + "-commands.jsonl")).open("w")
        self.p = subprocess.Popen(
            [str(cli), "mcp", "--headless", "--structured", "--allow-path", str(out)],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.log,
            text=True, encoding="utf-8", cwd=out,
        )
        self.i = 0
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                "clientInfo": {"name": "W23-T320", "version": "1"}})
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
    def send(self, v):
        self.p.stdin.write(json.dumps(v) + "\n")
        self.p.stdin.flush()
    def rpc(self, method, params):
        self.i += 1
        self.send({"jsonrpc": "2.0", "id": self.i, "method": method, "params": params})
        while True:
            line = self.p.stdout.readline()
            if not line:
                raise RuntimeError("CLI ended before reply")
            msg = json.loads(line)
            if msg.get("id") != self.i:
                continue
            assert "error" not in msg, msg
            return msg["result"]
    def cmd(self, name, params=None):
        params = params or {}
        reply = self.rpc("tools/call", {"name": "execute",
                         "arguments": {"command": name, "params": params, "verbose": True}})
        self.trace.write(json.dumps({"command": name, "params": params, "reply": reply}) + "\n")
        self.trace.flush()
        assert not reply.get("isError"), (name, reply)
        result = reply["structuredContent"]["result"]
        assert isinstance(result, dict), (name, result)
        return result
    def close(self):
        self.p.stdin.close()
        try:
            self.p.wait(timeout=10)
        finally:
            if self.p.poll() is None:
                self.p.terminate()
                self.p.wait(timeout=10)
            self.log.close()
            self.trace.close()
    def __enter__(self):
        return self
    def __exit__(self, *exc):
        self.close()

def build(s):
    named = {}
    for step in assembly["commands"]:
        reply = s.cmd(step["command"], step.get("params"))
        if "as" in step:
            name = step["as"]
            assert name not in named
            named[name] = reply["occurrence"]
            assert isinstance(named[name], int)
    assert {"first_holder", "second_holder", "block"} <= named.keys()
    s.cmd("assembly.bom.renumber", {"levels": "top"})
    created = s.cmd("drawing.create")
    assert created["sheets"][0]["size_mm"] == [594.0, 420.0]
    drawing = created["id"]
    sheet = created["sheets"][0]["id"]
    top = s.cmd("drawing.view.base", {"sheet": sheet, "view": "top", "scale": "1:2",
                                      "position_mm": [150, 150]})["view"]
    # Preserve the actual defaults from this build. Clone the existing name field
    # column, then change only its key and heading; all other columns stay intact.
    added = s.cmd("drawing.table.add", {"sheet": sheet, "kind": "parts_list",
                  "set": {"list": {"levels": "top"}, "place": {"at": [330, 250]}}})
    list_id = added["table"]
    columns = copy.deepcopy(added["record"]["table"]["columns"])
    assert not any(c["name"] == "part_number" for c in columns)
    part = copy.deepcopy(next(c for c in columns if c["name"] == "name"))
    part["name"], part["heading"], part["printed"] = "part_number", "PART NO.", True
    def change_key(v):
        if isinstance(v, dict):
            for k, item in v.items():
                if k == "key" and item == "name":
                    v[k] = "part_number"
                else:
                    change_key(item)
        elif isinstance(v, list):
            for item in v:
                change_key(item)
    change_key(part["content"])
    assert '"part_number"' in json.dumps(part["content"])
    columns.insert(next(i for i, c in enumerate(columns) if c["name"] == "name"), part)
    edited = s.cmd("drawing.table.edit", {"table": list_id, "set": {"columns": columns}})
    # Column.printed defaults to true and is omitted from the saved record when true.
    def canonical_columns(values):
        return [dict(c, printed=c.get("printed", True)) for c in values]
    actual = edited["record"]["table"]["columns"]
    assert canonical_columns(actual) == canonical_columns(columns), (actual, columns)
    return named, drawing, sheet, top, list_id

def group(scene, identifier):
    return next(g for g in scene["scene"]["groups"] if g["object"] == numeric_id(identifier))

def words(g):
    return [i["text"] for i in g["items"] if i["kind"] == "text"]

def table(s, sheet, lid, holders):
    info = s.cmd("drawing.table.inspect", {"table": lid})
    assert info["status"] == "ok" and not info.get("warnings"), info
    x0, y0, x1, y1 = info["outline_mm"]
    # Existing successful diagnostic layout is in this area. Check bounds,
    # not an exact font-dependent width. Final overlap judgment is visual.
    assert abs(x0 - 330) < 0.01 and abs(y1 - 250) < 0.01, info
    assert 0 < x0 < x1 < 594 and 200 < y0 < y1 < 420, info
    assert len(info["rows"]) == 3, info
    scene = s.cmd("drawing.scene", {"sheet": sheet})
    text = words(group(scene, lid))
    for word in ("PART NO.", "BP-100", "HL-300", "SC-M6"):
        assert word in text, (word, text)
    # Verify the hand-counted model separately, and the actual placed cells visually.
    return {"holders_expected": holders, "outline_mm": info["outline_mm"], "printed_words": text}

def counted(s, drawing, holders):
    s.cmd("drawing.close")
    rows = s.cmd("assembly.bom", {"levels": "top"})["rows"]
    want = recipes["W23-AS-03"]["expect"]["rows" if holders == 2 else "rows_after_delete"]
    assert [(str(r["item"]), r["part_number"], r["count"]) for r in rows] == [
        (r["item"], r["part_number"], r["quantity"]) for r in want], rows
    s.cmd("drawing.open", {"drawing": drawing})

def model_edit(s, drawing, name, params=None):
    s.cmd("drawing.close")
    s.cmd(name, params)
    s.cmd("drawing.open", {"drawing": drawing})

def export(s, sheet, name):
    result = {}
    for ext in ("svg", "png"):
        path = out / (name + "." + ext)
        args = {"sheet": sheet, "format": ext, "path": str(path), "stamp": False}
        if ext == "png":
            args["dpi"] = 150
        reply = s.cmd("drawing.export", args)
        assert not reply.get("outside_sheet"), reply
        assert path.is_file() and path.stat().st_size > 0
        if ext == "svg":
            ET.parse(path)
        else:
            assert path.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n"
        result[ext] = hashlib.sha256(path.read_bytes()).hexdigest()
    return result

def add_balloons(s, named, top, lid):
    ids = []
    for holder, point, at in (("first_holder", [50,10,40], [0,60]),
                              ("second_holder", [50,50,40], [40,60])):
        r = s.cmd("drawing.balloon.add", {"view": top,
                   "edge": {"point": point, "path": [named[holder], named["block"]]},
                   "at": at, "parts_list": lid})
        assert r["status"] == "ok"
        ids.append(r["balloon"])
    assert len(set(ids)) == 2
    return ids

def balloons(s, named, sheet, ids, lost=False, item="2"):
    scene = s.cmd("drawing.scene", {"sheet": sheet})
    result = []
    for i, bid in enumerate(ids):
        r = s.cmd("drawing.balloon.inspect", {"balloon": bid})
        removed = lost and i == 1
        assert r["occurrence"] == [named[("first_holder","second_holder")[i]], named["block"]]
        assert r["status"] == ("lost" if removed else "ok"), r
        assert r["row_status"] == ("not_found" if removed else "ok"), r
        g = group(scene, bid)
        if removed:
            assert not words(g) and not any(x["kind"] == "fill" for x in g["items"]), g
            assert any(x["kind"] == "stroke" and x.get("closed") for x in g["items"]), g
        else:
            assert str(r["item"]) == item and words(g) == [item], (r,g)
        result.append(r)
    return result

def revisions(s, nums, tag=None):
    r = s.cmd("drawing.inspect")["revisions"]
    assert [str(x["revision"]) for x in r["rows"]] == nums and str(r["next"]) == "4", r
    if tag is not None:
        t = next(x for x in r["tags"] if x["tag"] == tag)
        assert str(t["shows"]) == "3" and not t["lost"] and t["at"] == [200,120], t
    return r

with Session("as03-as04") as s:
    named, drawing, sheet, top, lid = build(s)
    counted(s, drawing, 2)
    checks["AS03_initial"] = table(s, sheet, lid, 2)
    initial = export(s, sheet, "as03-before")
    model_edit(s, drawing, "selection.delete", {"occurrences": [named["second_holder"]]})
    counted(s, drawing, 1)
    checks["AS03_deleted"] = table(s, sheet, lid, 1)
    export(s, sheet, "as03-deleted")
    model_edit(s, drawing, "edit.undo")
    counted(s, drawing, 2)
    checks["AS03_undo"] = table(s, sheet, lid, 2)
    assert export(s, sheet, "as03-undo") == initial
    ids = add_balloons(s, named, top, lid)
    before = balloons(s, named, sheet, ids)
    original = export(s, sheet, "as04-before")
    model_edit(s, drawing, "selection.delete", {"occurrences": [named["second_holder"]]})
    after = balloons(s, named, sheet, ids, lost=True)
    assert after[1]["record"] == before[1]["record"]
    table(s, sheet, lid, 1)
    export(s, sheet, "as04-deleted")
    model_edit(s, drawing, "edit.undo")
    balloons(s, named, sheet, ids)
    assert export(s, sheet, "as04-undo") == original
    model_edit(s, drawing, "component.metadata.set", {"component": "Holder", "bom_type": "phantom"})
    checks["AS04_phantom"] = balloons(s, named, sheet, ids, item="4")
    export(s, sheet, "as04-phantom")

with Session("as05-as06") as s:
    named, drawing, sheet, top, lid = build(s)
    ids = add_balloons(s, named, top, lid)
    rev = s.cmd("drawing.table.add", {"sheet": sheet, "kind": "revision"})["table"]
    rows = [s.cmd("drawing.revision.add", {"set": {"description": desc, "designer": "BS", "date": date}})["row"]
            for desc, date in (("First issue","2026-11-03"),("Withdrawn","2026-11-04"),("Holder moved","2026-11-05"))]
    revisions(s, ["1","2","3"])
    export(s, sheet, "as05-three")
    s.cmd("drawing.revision.delete", {"row": rows[1]})
    tag = s.cmd("drawing.revision.tag.add", {"row": rows[2], "sheet": sheet, "at": [200,120]})["tag"]
    before_revs = revisions(s, ["1","3"], tag)
    export(s, sheet, "as05-tag")
    model_edit(s, drawing, "occurrence.move", {"occurrence": named["second_holder"], "space": "world", "translate": [0,30,0]})
    assert revisions(s, ["1","3"], tag) == before_revs
    table(s, sheet, lid, 2)
    balloons(s, named, sheet, ids)
    scene = s.cmd("drawing.scene", {"sheet": sheet})
    assert "3" in words(group(scene, tag))
    assert {"First issue","Holder moved"} <= set(words(group(scene, rev)))
    export(s, sheet, "as05-moved")
    before = export(s, sheet, "as06-before")
    path = str(out / "assembly.solidcraft")
    s.cmd("file.save", {"path": path})
    s.cmd("doc.open", {"path": path})
    s.cmd("drawing.open", {"drawing": drawing})
    assert revisions(s, ["1","3"], tag) == before_revs
    table(s, sheet, lid, 2)
    balloons(s, named, sheet, ids)
    after = export(s, sheet, "as06-after")
    for ext in ("svg","png"):
        assert (out / ("as06-before."+ext)).read_bytes() == (out / ("as06-after."+ext)).read_bytes()
    checks["AS06"] = {"before": before, "after": after, "bytes_equal": True}
    export(s, sheet, "as05-reopened")

checks["scope"] = {"visual_acceptance": "PENDING_MANUAL_INSPECTION", "desktop": "NOT_RUN",
                   "product_code_changed": False, "native_tests_recompiled": False,
                   "layout_mm": [330,250], "part_number_heading": "PART NO."}
(out / "checks.json").write_text(json.dumps(checks, indent=2) + "\n")
print("PASS: corrected layout rendered and automated checks passed; manual visual acceptance pending")
