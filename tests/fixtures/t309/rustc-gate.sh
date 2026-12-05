#!/usr/bin/env bash
set -euo pipefail
args=("$@")
name=
is_test=0
is_compile=0
for ((i=1;i<${#args[@]};i++)); do
    case "${args[i]}" in
        --crate-name) name="${args[i+1]:-}" ;;
        --test) is_test=1 ;;
        --emit|--emit=*) is_compile=1 ;;
    esac
done
if [[ "${T309_GATE:-0}" == 1 && "$name" == solidcraft_engine && "$is_test" == 1 ]]; then
    printf '%s\n' 'engine test rustc intentionally not started' > "$T309_GATE_MARKER"
    printf '%s\n' 'T309_GATE: engine test rustc intentionally not started' >&2
    exit 86
fi
if [[ "${T310_FINAL_ONLY:-0}" == 1 && "$is_compile" == 1 && "$name" == solidcraft_io && "$is_test" == 0 ]]; then
    printf '%s\n' "$name" >> "$T326_REFRESH_MARKER"
elif [[ "${T310_FINAL_ONLY:-0}" == 1 && "$is_compile" == 1 && ( "$name" != solidcraft_engine || "$is_test" != 1 ) ]]; then
    printf '%s\n' "$name" >> "$T310_UNEXPECTED_MARKER"
    printf 'T310: unexpected compiler invocation for %s; final stage refused\n' "$name" >&2
    exit 87
fi
exec "$@"
