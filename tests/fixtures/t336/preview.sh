#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t336-results"
native="$RUNNER_TEMP/t336-native"
grade="$RUNNER_TEMP/t336-grade"
mkdir -p "$out"
(cd "$native"; sha256sum --strict -c SHA256SUMS) | tee "$out/t328-check.txt"
(cd "$grade"; sha256sum --strict -c SHA256SUMS) | tee "$out/t329-check.txt"
printf '%s\n' 817a00ac1e7d42280afc415b18638c2f72ca93f7 "$TESTED_TREE" "$PR_HEAD" | cmp - "$native/candidate.txt"
printf '%s\n' df6f72962dd79b6406c4225816c4f17cccb89451 "$TESTED_TREE" "$PR_HEAD" | cmp - "$grade/candidate.txt"
cmp "$native/junit.xml" "$grade/junit.xml"
cmp "$native/junit-summary.json" "$grade/junit-summary.json"
jq -e '.executed == 169 and .passed == 169 and .failed == [] and .missing_required == [] and (.required | length) == 12' "$grade/junit-summary.json"
test "$(cat "$native/nextest-exit.txt")" = 0
grep -Fx 'PASS: original T328 169/169 native tests and 12/12 required tests verified, official pinned-version known-failing grading passed. No native test rebuild or rerun; T329 is grading only.' "$grade/result.txt"
git --version | tee "$out/git-version.txt"
check_refs() {
    test "$(git ls-remote https://github.com/Benny1496/solidcraft.git refs/heads/feature/issue-15776-drawings-20261113 | cut -f1)" = "$PR_HEAD"
    test "$(git ls-remote https://github.com/tangency-labs/solidcraft.git refs/heads/main | cut -f1)" = "$MAIN"
}
# The pins identify the snapshot. Main may advance while a read-only check runs;
# record both live refs and require the PR head to remain unchanged.
record_refs() {
    git ls-remote https://github.com/Benny1496/solidcraft.git refs/heads/feature/issue-15776-drawings-20261113
    git ls-remote https://github.com/tangency-labs/solidcraft.git refs/heads/main
}
record_refs > "$out/refs-before.txt"
test "$(head -n1 "$out/refs-before.txt" | cut -f1)" = "$PR_HEAD"
git fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/Benny1496/solidcraft.git "$PR_HEAD"
git switch --detach FETCH_HEAD
test "$(git rev-parse HEAD)" = "$PR_HEAD"
test -z "$(git status --porcelain)"
git apply --check --index "$native/reviewed-candidate.patch"
git apply --index "$native/reviewed-candidate.patch"
test "$(git write-tree)" = "$TESTED_TREE"
git diff --cached --check
git diff --cached --name-only > "$out/changed-files.txt"
cmp "$native/changed-files.txt" "$out/changed-files.txt"
test "$(wc -l < "$out/changed-files.txt")" -eq 9
git -c user.name='SolidCraft validation' -c user.email='validation@example.invalid' commit -m 'fix(drawings): address four dimension status and repair review findings'
candidate=$(git rev-parse HEAD)
test "$(git rev-parse HEAD^{tree})" = "$TESTED_TREE"
test "$(git rev-parse HEAD^)" = "$PR_HEAD"
git show -s --format='%H%n%T%n%P' HEAD > "$out/candidate.txt"
git diff --binary --full-index "$PR_HEAD" HEAD > "$out/reviewed-candidate.patch"
cmp "$native/reviewed-candidate.patch" "$out/reviewed-candidate.patch"
# Exact source blobs for subsequent regular API publication; no remote product writes.
python3 -I - "$out" <<'PY'
import json,pathlib,subprocess,sys
out=pathlib.Path(sys.argv[1])
files=[]
for name in (out/"changed-files.txt").read_text().splitlines():
    p=pathlib.Path(name)
    files.append({"path":name,"blob":subprocess.check_output(["git","hash-object",name],text=True).strip(),"content":p.read_text(encoding="utf-8")})
(out/"publication-bundle.json").write_text(json.dumps({"files":files},ensure_ascii=False,indent=2)+"\n")
PY
git fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/tangency-labs/solidcraft.git "$BASE" "$MAIN"
git cat-file -e "$BASE^{commit}"
git cat-file -e "$MAIN^{commit}"
# Explicit merge-base verified via GitHub compare before launch. The shallow
# objects suffice for a real three-way tree merge, not a shallow ancestry guess.
git merge-tree --write-tree --merge-base="$BASE" "$MAIN" "$PR_HEAD" > "$out/old-merge.txt" 2> "$out/old-merge.stderr"
git merge-tree --write-tree --merge-base="$BASE" "$MAIN" "$candidate" > "$out/new-merge.txt" 2> "$out/new-merge.stderr"
oldtree=$(head -n1 "$out/old-merge.txt")
newtree=$(head -n1 "$out/new-merge.txt")
git cat-file -e "$oldtree^{tree}"
git cat-file -e "$newtree^{tree}"
test ! -s "$out/old-merge.stderr"
test ! -s "$out/new-merge.stderr"
git diff --check "$MAIN" "$newtree"
git diff --name-only "$oldtree" "$newtree" > "$out/merge-delta.txt"
cmp "$out/changed-files.txt" "$out/merge-delta.txt"
git diff --name-only "$BASE" "$PR_HEAD" > "$out/old-pr-files.txt"
git diff --name-only "$MAIN" "$newtree" > "$out/merged-pr-files.txt"
cmp "$out/old-pr-files.txt" "$out/merged-pr-files.txt"
test "$(wc -l < "$out/merged-pr-files.txt")" -eq 12
# If main touched any tested product file, report it explicitly instead of
# implying that the merged tree itself has been runtime tested.
python3 -I - "$out" "$candidate" "$newtree" <<'PY'
import json,pathlib,subprocess,sys
out=pathlib.Path(sys.argv[1])
candidate,merged=sys.argv[2:]
def blob(ref,path):
    return subprocess.check_output(["git","rev-parse",f"{ref}:{path}"],text=True).strip()
entries=[]
for path in (out/"merged-pr-files.txt").read_text().splitlines():
    before,after=blob(candidate,path),blob(merged,path)
    entries.append({"path":path,"tested_blob":before,"merged_blob":after,"identical":before==after})
(out/"merge-product-blobs.json").write_text(json.dumps(entries,indent=2)+"\n")
print(json.dumps(entries,indent=2))
PY
record_refs > "$out/refs-after.txt"
test "$(head -n1 "$out/refs-after.txt" | cut -f1)" = "$PR_HEAD"
printf '%s\n' "$MAIN" "$BASE" "$oldtree" "$newtree" > "$out/merge-pins.txt"
test -z "$(git status --porcelain)"


# Make a local one-parent merge preview on the pinned main snapshot.
preview=$(printf '%s\n' 'T336 local PR16310 integration preview' | git -c user.name='SolidCraft validation' -c user.email='validation@example.invalid' commit-tree "$newtree" -p "$MAIN")
git switch --detach "$preview"
git update-ref refs/remotes/origin/main "$MAIN"
test "$(git rev-parse HEAD^{tree})" = "$newtree"
test "$(git rev-parse HEAD^)" = "$MAIN"
test "$(git merge-base HEAD refs/remotes/origin/main)" = "$MAIN"
git diff --name-only "$MAIN" HEAD > "$out/repo-check-scope.txt"
cmp "$out/merged-pr-files.txt" "$out/repo-check-scope.txt"
git show -s --format='%H%n%T%n%P' HEAD > "$out/merged-candidate.txt"
git diff --check "$MAIN" HEAD
test -z "$(git status --porcelain)"

git fetch --no-tags --no-recurse-submodules --depth=1 https://github.com/tangency-labs/solidcraft.git 2203e29baa70bfe97d28385c1c15e67703bc50c6
git diff --name-only 2203e29baa70bfe97d28385c1c15e67703bc50c6 "$MAIN" > "$out/main-delta.txt"
git diff 2203e29baa70bfe97d28385c1c15e67703bc50c6 "$MAIN" -- crates/doc/src/drawing/dimension.rs crates/engine/src/cmd/drawing_dimension.rs crates/engine/src/schema/drawing_dimension.rs crates/engine/src/drawing_scene.rs crates/ui-egui/src/drawing_workspace/dimension.rs > "$out/relevant-main.patch"
printf '%s\n' 'PASS: Git integration only; no compilation or runtime tests.' > "$out/result.txt"
