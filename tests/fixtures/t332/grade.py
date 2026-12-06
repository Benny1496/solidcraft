import json, pathlib, sys, xml.etree.ElementTree as ET
mode, root = sys.argv[1], pathlib.Path(sys.argv[2])
expected = set((root/"expected-tests.txt").read_text().splitlines())
assert len(expected) == 20
active = {}
if mode == "list":
    data = json.loads((root/"test-list.json").read_text())
    for suite in data["rust-suites"].values():
        for name, case in suite.get("testcases", {}).items():
            if case["filter-match"]["status"] != "matches" or case["ignored"]:
                continue
            assert suite["package-name"] == "solidcraft-ui-egui" and name not in active
            active[name] = True
elif mode == "junit":
    for suite in ET.parse(root/"junit.xml").getroot().iter("testsuite"):
        for case in suite.findall("testcase"):
            if case.find("skipped") is not None:
                continue
            name = case.attrib["name"]
            assert suite.attrib["name"] == "solidcraft-ui-egui" and name not in active
            active[name] = not any(case.find(k) is not None for k in ("failure","error"))
else:
    raise ValueError(mode)
summary = dict(executed=len(active), passed=sum(active.values()), failed=sorted(n for n, ok in active.items() if not ok), missing=sorted(expected-set(active)), unexpected=sorted(set(active)-expected))
(root/(mode+"-summary.json")).write_text(json.dumps(summary, indent=2)+"\n")
print(json.dumps(summary, indent=2))
assert set(active) == expected and all(active.values()), summary
