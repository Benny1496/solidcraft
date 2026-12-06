#!/usr/bin/env bash
set -euo pipefail
out="$RUNNER_TEMP/t332-results"
scripts="$RUNNER_TEMP/t332-scripts"
mode="$1"
test "$(git rev-parse HEAD^{tree})" = "$(cat "$out/new-merge.txt")"
test -z "$(git status --porcelain --untracked-files=no)"
test "$(wc -l < "$scripts/expected-tests.txt")" -eq 20
filter=$(python3 -I - "$scripts/expected-tests.txt" <<'PY'
import pathlib, re, sys
names=pathlib.Path(sys.argv[1]).read_text().splitlines()
assert len(names)==len(set(names))==20
assert all(re.fullmatch(r"[a-zA-Z0-9_]+(?:::[a-zA-Z0-9_]+)+", n) for n in names)
print("package(=solidcraft-ui-egui) & ("+" | ".join("test(="+n+")" for n in names)+")")
PY
)
printf '%s\n' "$filter" > "$out/test-filter.txt"
args=(-p solidcraft-ui-egui --lib --cargo-profile ci --locked --cargo-verbose --profile ci --ignore-default-filter -E "$filter")
screen=(-a -s '-screen 0 1280x720x24 +extension GLX -nolisten tcp')
junit="$CARGO_TARGET_DIR/nextest/ci/junit.xml"
if [ "$mode" = build ]; then
    cp "$scripts/expected-tests.txt" "$out/expected-tests.txt"
    { date -u; git show -s --format='%H%n%T%n%P' HEAD; rustc -vV; cargo -V; cargo nextest --version; free -h; df -h .; echo "CARGO_BUILD_JOBS=$CARGO_BUILD_JOBS"; } | tee "$out/runtime.txt"
    printf '%q ' xvfb-run "${screen[@]}" cargo nextest list "${args[@]}" --message-format json | tee "$out/build-command.txt"
    echo
    set +e
    { xvfb-run "${screen[@]}" cargo nextest list "${args[@]}" --message-format json > "$out/test-list.json"; } 2>&1 | tee "$out/build.log"
    codes=("${PIPESTATUS[@]}")
    set -e
    printf '%s\n' "${codes[0]}" > "$out/build-exit.txt"
    printf '%s\n' "${codes[1]}" > "$out/build-tee-exit.txt"
    test "${codes[0]}" -eq 0
    test "${codes[1]}" -eq 0
    python3 -I "$scripts/grade.py" list "$out" | tee "$out/list-check.log"
elif [ "$mode" = test ]; then
    test "$(cat "$out/build-exit.txt")" = 0
    test -s "$out/list-check.log"
    if [ -e "$junit" ]; then
        test -f "$junit" && test ! -L "$junit"
        mv "$junit" "$out/previous-junit.xml"
    fi
    printf '%q ' xvfb-run "${screen[@]}" cargo nextest run "${args[@]}" --no-tests=fail --no-fail-fast --retries 0 --test-threads 2 | tee "$out/test-command.txt"
    echo
    set +e
    xvfb-run "${screen[@]}" cargo nextest run "${args[@]}" --no-tests=fail --no-fail-fast --retries 0 --test-threads 2 2>&1 | tee "$out/nextest.log"
    codes=("${PIPESTATUS[@]}")
    set -e
    printf '%s\n' "${codes[0]}" > "$out/nextest-exit.txt"
    printf '%s\n' "${codes[1]}" > "$out/tee-exit.txt"
    if [ -s "$junit" ]; then cp "$junit" "$out/junit.xml"; fi
    grep -Ec '^[[:space:]]*Fresh ' "$out/nextest.log" > "$out/fresh-count.txt" || true
    grep -Ec '^[[:space:]]*Compiling ' "$out/nextest.log" > "$out/compiling-count.txt" || true
    test "${codes[1]}" -eq 0
    test "${codes[0]}" -eq 0
    test -s "$out/junit.xml"
elif [ "$mode" = grade ]; then
    test -s "$out/junit.xml"
    python3 -I "$scripts/grade.py" junit "$out" | tee "$out/junit-check.log"
    cargo xtask known-failing --junit "$out/junit.xml" --nextest-exit "$(cat "$out/nextest-exit.txt")" 2>&1 | tee "$out/known-failing.log"
    test "$(cat "$out/nextest-exit.txt")" = 0
    test "$(cat "$out/tee-exit.txt")" = 0
    test "$(git rev-parse HEAD^{tree})" = "$(cat "$out/new-merge.txt")"
    test -z "$(git status --porcelain --untracked-files=no)"
    printf '%s\n' 'PASS: exact 20/20 native UI tests on pinned integration tree; no standalone desktop or full CI run.' | tee "$out/result.txt"
else
    exit 2
fi
