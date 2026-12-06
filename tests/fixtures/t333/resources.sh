#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t333-results"
test "$(git rev-parse HEAD^{tree})" = "$CANDIDATE_TREE"
# Record package-input copies that nextest archives may omit. Recreate only
# source-verified files in T334, at the exact recorded target-relative paths.
python3 -I - "$out" <<'PY'
import hashlib,json,pathlib,subprocess,sys
root=pathlib.Path.cwd()
target=root/"target"
records=[]
for folder in sorted((target/"ci/build").glob("*/out/package-inputs")):
    if not folder.is_dir(): continue
    for p in sorted(folder.rglob("*")):
        if not p.is_file(): continue
        rel=p.relative_to(folder)
        src=root/rel
        assert src.is_file(),str(rel)
        digest=lambda f: hashlib.file_digest(f.open("rb"),"sha256").hexdigest()
        h=digest(p)
        assert h==digest(src),str(rel)
        assert subprocess.check_output(["git","hash-object",str(src)])==subprocess.check_output(["git","rev-parse","HEAD:"+rel.as_posix()]),str(rel)
        records.append(dict(path=p.relative_to(target).as_posix(),source=rel.as_posix(),sha256=h))
(pathlib.Path(sys.argv[1])/"package-inputs.json").write_text(json.dumps(records,indent=2)+"\n")
print("Package input files recorded:",len(records))
PY
test -s "$out/package-inputs.json"
