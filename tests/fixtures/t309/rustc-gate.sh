#!/usr/bin/env bash
set -euo pipefail
args=("$@")
name=
is_test=0
for ((i=1;i<${#args[@]};i++)); do
    case "${args[i]}" in
        --crate-name) name="${args[i+1]:-}" ;;
        --test) is_test=1 ;;
    esac
done
if [[ "${T309_GATE:-0}" == 1 && "$name" == solidcraft_engine && "$is_test" == 1 ]]; then
    printf '%s\n' 'engine test rustc intentionally not started' > "$T309_GATE_MARKER"
    printf '%s\n' 'T309_GATE: engine test rustc intentionally not started' >&2
    exit 86
fi
exec "$@"
