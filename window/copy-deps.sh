#!/bin/bash
# copy-deps.sh — Copy MinGW DLL dependencies for a given binary
#
# Usage: copy-deps.sh <binary> [mingw_prefix]
#   e.g.: copy-deps.sh PXView.exe /ucrt64
#         copy-deps.sh PXView.exe /clangarm64
#
# Resolves transitive DLL dependencies residing under the specified MSYS2
# MinGW prefix and copies them into the current directory.
# Prefers ntldd (native PE parser, works reliably for ARM64 binaries under
# CLANGARM64 where MSYS2's x86_64 ldd may fail), falling back to ldd and
# finally recursive llvm-objdump/objdump import table scanning.

BINARY="$1"
MINGW_PREFIX="${2:-${MINGW_PREFIX:-${MSYSTEM_PREFIX:-/ucrt64}}}"
MINGW_PREFIX="${MINGW_PREFIX%/}"

if [ -z "$BINARY" ]; then
    echo "ERROR: copy-deps.sh: no binary specified"
    echo "Usage: copy-deps.sh <binary> [mingw_prefix]"
    exit 1
fi

if [ ! -f "$BINARY" ]; then
    echo "ERROR: copy-deps.sh: binary not found: $BINARY"
    exit 1
fi

MINGW_PREFIX_LC=$(printf '%s' "$MINGW_PREFIX" | tr '[:upper:]' '[:lower:]')
deps_to_copy=""
resolver=""

# 1. Preferred: ntldd -R (native PE parser; supports x86_64 and ARM64)
if command -v ntldd >/dev/null 2>&1; then
    raw_ntldd=$(ntldd -R "$BINARY" 2>/dev/null | tr -d '\r' || true)
    if [ -n "$raw_ntldd" ]; then
        resolver="ntldd"
        while IFS= read -r win_path; do
            win_path="${win_path%"${win_path##*[![:space:]]}"}"
            [ -n "$win_path" ] || continue
            unix_path=$(cygpath -u "$win_path" 2>/dev/null || printf '%s' "$win_path")
            unix_lc=$(printf '%s' "$unix_path" | tr '[:upper:]' '[:lower:]')
            case "$unix_lc" in
                "${MINGW_PREFIX_LC}/"*)
                    deps_to_copy="${deps_to_copy}${unix_path}"$'\n'
                    ;;
            esac
        done < <(printf '%s\n' "$raw_ntldd" | sed -n 's/.*=>[[:space:]]*\(.*[^[:space:]]\)[[:space:]]*(0x[0-9a-fA-F]*).*/\1/p')
    fi
fi

# 2. Fallback: ldd (works on UCRT64 x86_64)
if [ -z "$deps_to_copy" ] && command -v ldd >/dev/null 2>&1; then
    raw_ldd=$(ldd "$BINARY" 2>/dev/null | tr -d '\r' || true)
    if [ -n "$raw_ldd" ]; then
        resolver="ldd"
        deps_to_copy=$(printf '%s\n' "$raw_ldd" | grep -i "$MINGW_PREFIX" | awk '{print $3}' || true)
    fi
fi

# 3. Fallback: recursive PE import scan via llvm-objdump / objdump
if [ -z "$deps_to_copy" ]; then
    OBJDUMP_BIN=""
    if command -v llvm-objdump >/dev/null 2>&1; then
        OBJDUMP_BIN="llvm-objdump"
    elif command -v objdump >/dev/null 2>&1; then
        OBJDUMP_BIN="objdump"
    fi

    if [ -n "$OBJDUMP_BIN" ] && [ -d "${MINGW_PREFIX}/bin" ]; then
        resolver="$OBJDUMP_BIN"
        declare -A visited=()
        queue=("$BINARY")
        idx=0
        while [ "$idx" -lt "${#queue[@]}" ]; do
            cur="${queue[$idx]}"
            idx=$((idx + 1))
            while IFS= read -r dll_name; do
                [ -n "$dll_name" ] || continue
                dll_lc=$(printf '%s' "$dll_name" | tr '[:upper:]' '[:lower:]')
                if [ -n "${visited[$dll_lc]+x}" ]; then
                    continue
                fi
                cand="${MINGW_PREFIX}/bin/${dll_name}"
                if [ -f "$cand" ]; then
                    visited["$dll_lc"]=1
                    deps_to_copy="${deps_to_copy}${cand}"$'\n'
                    queue+=("$cand")
                fi
            done < <("$OBJDUMP_BIN" -p "$cur" 2>/dev/null | tr -d '\r' | sed -n 's/^[[:space:]]*DLL Name:[[:space:]]*//p')
        done
    fi
fi

if [ -z "$deps_to_copy" ]; then
    echo "WARNING: copy-deps.sh: no MinGW dependencies resolved for $BINARY (prefix: $MINGW_PREFIX)"
    exit 0
fi

# Copy each unique dependency to the current directory
count=0
while IFS= read -r dep; do
    [ -n "$dep" ] || continue
    if [ -f "$dep" ]; then
        cp "$dep" .
        count=$((count + 1))
    else
        echo "WARNING: copy-deps.sh: dependency not found: $dep"
    fi
done < <(printf '%s\n' "$deps_to_copy" | sort -u)

echo "copy-deps: $count DLLs copied for $BINARY (from $MINGW_PREFIX via $resolver)"
