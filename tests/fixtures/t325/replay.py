#!/usr/bin/env python3
"""Replay the exact written recipe steps via the already-tested T319 CLI.
Headless automated checks only; not a new native compilation or desktop test."""
import importlib.util
import json
import pathlib
import subprocess
import sys
import xml.etree.ElementTree as ET

sys.dont_write_bytecode = True
cli, inputs, out = map(lambda x: pathlib.Path(x).resolve(), sys.argv[1:4])
out.mkdir(parents=True, exist_ok=True)
assembly = json.loads((inputs / "assembly.json").read_text())
contract = json.loads((inputs / "cases.json").read_text())
recipes = {x["id"]: x for x in contract["cases"]}
spec = importlib.util.spec_from_file_location("w23_validate", inputs / "validate.py")
validator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(validator)
checks = []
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
                                "clientInfo": {"name": "W23-T325", "version": "1"}})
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


def bind(s):
    named = {}
    for step in assembly["commands"]:
        reply = s.cmd(step["command"], step.get("params"))
        if "as" in step:
            name = step["as"]
            assert name not in named
            named[name] = reply["occurrence"]
            assert type(named[name]) is int
    return named

def resolve(value, names):
    if isinstance(value, dict):
        if set(value) == {"ref"}:
            return names[value["ref"]]
        return {k: resolve(v, names) for k, v in value.items()}
    if isinstance(value, list):
        return [resolve(v, names) for v in value]
    return value

def execute(s, step, names, directory):
    cmd = step["do"]
    params = resolve(step.get("params", {}), names)
    if cmd in ("file.save", "doc.open", "drawing.export"):
        path = (directory / params["path"]).resolve()
        assert path.parent == directory, path
        params["path"] = str(path)
    result = s.cmd(cmd, params)
    if "capture" in step:
        alias = step["as"]
        assert alias not in names
        value = result[step["capture"]]
        assert isinstance(value, str) and value, (cmd, value)
        names[alias] = value
        if cmd == "drawing.create":
            assert result["sheets"][0]["size_mm"] == [594.0, 420.0], result
    if cmd == "drawing.export":
        assert not result.get("outside_sheet"), result
        path = pathlib.Path(params["path"])
        assert path.is_file() and path.stat().st_size
        ET.parse(path)
        names[step["as"]] = path
    return result

def group(scene, identifier):
    return next(g for g in scene["scene"]["groups"] if g["object"] == numeric_id(identifier))

def words(g):
    return [i["text"] for i in g["items"] if i["kind"] == "text"]

def bom(s, names):
    # Read-only model query, restoring the exact drawing before any next recipe step.
    s.cmd("drawing.close")
    rows = s.cmd("assembly.bom", {"levels": "top"})["rows"]
    s.cmd("drawing.open", {"drawing": names["drawing"]})
    return rows

def check_rows(s, names, expected):
    info = s.cmd("drawing.table.inspect", {"table": names["parts_list"]})
    assert info["status"] == "ok" and not info.get("warnings"), info
    x0, y0, x1, y1 = info["outline_mm"]
    assert abs(x0 - 330) < .01 and abs(y1 - 250) < .01 and 0 < x0 < x1 < 594 and 200 < y0 < y1 < 420, info
    assert len(info["rows"]) == len(expected), info
    sheet = s.cmd("drawing.inspect")["sheets"][0]["id"]
    text = words(group(s.cmd("drawing.scene", {"sheet": sheet}), names["parts_list"]))
    assert "PART NO." in text and all(r["part_number"] in text for r in expected), text
    actual = bom(s, names)
    assert [(str(r["item"]), r["part_number"], r["count"]) for r in actual] == [
        (r["item"], r["part_number"], r["quantity"]) for r in expected], actual

def check_balloons(s, names, expected):
    # For phantom rows the item number comes from the actual current list, not a frozen value.
    rows = {r["part_number"]: str(r["item"]) for r in bom(s, names)}
    sheet = s.cmd("drawing.inspect")["sheets"][0]["id"]
    scene = s.cmd("drawing.scene", {"sheet": sheet})
    for alias, want in expected.items():
        bid = names[alias]
        r = s.cmd("drawing.balloon.inspect", {"balloon": bid})
        assert r["balloon"] == bid and r["occurrence"] == [names[n] for n in want["occurrence"]], r
        assert r["status"] == want["status"], r
        g = group(scene, bid)
        if want["status"] == "lost":
            assert r["row_status"] == "not_found", r
            assert not words(g) and not any(i["kind"] == "fill" for i in g["items"]), g
            assert any(i["kind"] == "stroke" and i.get("closed") for i in g["items"]), g
        else:
            assert r["row_status"] == "ok" and r["parts_list"] == names["parts_list"], r
            item = want.get("item", rows[want["row"]])
            assert item == rows[want["row"]] and str(r["item"]) == item and words(g) == [item], (r,g)

def check_revisions(s, names, expected):
    rev = s.cmd("drawing.inspect")["revisions"]
    assert [str(x["revision"]) for x in rev["rows"]] == expected["revisions"], rev
    assert str(rev["next"]) == expected["next"], rev
    if "tags" in expected:
        for want in expected["tags"]:
            t = next(x for x in rev["tags"] if x["tag"] == names["revision_tag"])
            assert str(t["shows"]) == want["revision"] and not t["lost"] and t["at"] == want["at_mm"], t

def check_combined(s, names):
    check_rows(s, names, recipes["W23-AS-03"]["expect"]["rows"])
    check_balloons(s, names, recipes["W23-AS-04"]["expect"]["both_ok"])
    check_revisions(s, names, recipes["W23-AS-05"]["expect"]["after_delete"])
    sheet = s.cmd("drawing.inspect")["sheets"][0]["id"]
    scene = s.cmd("drawing.scene", {"sheet": sheet})
    assert "3" in words(group(scene, names["revision_tag"]))
    assert {"First issue","Holder moved"} <= set(words(group(scene, names["revision_table"])))

for case in contract["cases"]:
    label = case["id"]
    directory = out / label
    directory.mkdir()
    with Session(label) as s:
        names = bind(s)
        expanded = validator.expand_recipe(case, recipes)
        for owner, step in expanded:
            execute(s, step, names, directory)
            check = step.get("check")
            if check:
                want = recipes[owner]["expect"][check]
                if owner == "W23-AS-03":
                    check_rows(s, names, want)
                elif owner == "W23-AS-04":
                    check_balloons(s, names, want)
                elif owner == "W23-AS-05":
                    check_revisions(s, names, want)
                elif owner == "W23-AS-06":
                    assert check == "same_export"
                    assert names["before"].read_bytes() == names["after"].read_bytes()
                    check_combined(s, names)
                else:
                    raise AssertionError(owner)
                checks.append({"recipe": label, "owner": owner, "check": check, "result": "PASS"})
        if label == "W23-AS-06":
            assert sum(step["do"] == "drawing.create" for _, step in expanded) == 1
            assert names["before"].read_bytes() == names["after"].read_bytes()

# Independent replay of the extended existing W23 test's visibility assertion.
# Start from the exact prefix up through the second balloon; do not run phantom or delete.
directory = out / "hidden-existing-balloon"
directory.mkdir()
with Session("hidden-existing-balloon") as s:
    names = bind(s)
    for _, step in validator.expand_recipe(recipes["W23-AS-04"], recipes):
        execute(s, step, names, directory)
        if step.get("as") == "second_balloon":
            break
    bid, view, second = names["second_balloon"], names["top_view"], names["second_holder"]
    before = s.cmd("drawing.balloon.inspect", {"balloon": bid})
    assert not before.get("warnings"), before
    s.cmd("drawing.view.edit", {"view": view, "set": {"hide": [[second]]}})
    warned = s.cmd("drawing.balloon.inspect", {"balloon": bid})
    assert warned["balloon"] == bid and warned["occurrence"] == [second, names["block"]]
    assert warned["record"] == before["record"] and warned["status"] == "ok", warned
    reason = f"view {view} doesn't draw this part now: its hide leaves out occurrence path [{second}]"
    assert warned["warnings"] == [reason], warned
    s.cmd("edit.undo")
    restored = s.cmd("drawing.balloon.inspect", {"balloon": bid})
    assert restored["record"] == before["record"] and restored["occurrence"] == before["occurrence"]
    assert not restored.get("warnings"), restored
    checks.append({"recipe": "existing-hidden-balloon", "result": "PASS", "warning": reason})
(out / "checks.json").write_text(json.dumps(checks, indent=2) + "\n")
print("PASS: exact expanded recipe command replay, expected checks, export equality and visibility warning; no new native binary or desktop run")
