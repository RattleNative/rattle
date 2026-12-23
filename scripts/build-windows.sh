#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
#
# Reproducible build script for the pure-native Windows x86-64 Rattle toolchain
# (rattle.exe + antt_facade.dll staging archive).
# Includes unified `--target aarch64-macos` cross-compilation support via
# `aarch64` and `aarch64_baseline` (zero LLVM, zero external linker/codesign).
#
# Prerequisites:
#   - Host Linux x86-64 compiler at rattle/build/rattle
#   - Prebuilt win-dev object directory at rattle/build/win-dev
#     (seeded from rattle/build/stage5 with updated PE32+/Win64 objects)
#   - Windows x86_64-pc-windows-msvc (or gnu) Cargo nightly toolchain for
#     compiling antt_facade.dll from the staged archive (run on Windows).
#
# Usage:
#   ./scripts/build-windows.sh [--rebuild-runtime] [--stage-dll] [--all]
#
# Options:
#   --rebuild-runtime  Recompile runtime/link/adapters objects from source,
#                      relink win-dev/bootstrap FIRST (bootstrap trap!), and
#                      then relink win-dev/rattle.exe using the new bootstrap.
#   --link-only        Relink win-dev/bootstrap and win-dev/rattle.exe from
#                      existing win-dev/*.object files (default if no flag).
#   --stage-dll        Generate antt.shims and create a dereferenced tarball
#                      for building antt_facade.dll via rattle/bootstrap/win-dll/.
#   --all              Run --rebuild-runtime and --stage-dll.
#   -h, --help         Show this help text.
#
# Environment overrides:
#   RATTLE_HOST   Path to host rattle binary (default: rattle/build/rattle)
#   WIN_DEV       Path to win-dev workspace  (default: rattle/build/win-dev)
#   DLL_OUT       Output tarball path        (default: rattle/build/win-dev/antt-facade-win-stage.tar.gz)
#   WIN_DLL_NAME  DLL import name            (default: antt_facade.dll)

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RATTLE_DIR="$REPO_ROOT/rattle"
RATTLE_HOST="${RATTLE_HOST:-$RATTLE_DIR/build/rattle}"
WIN_DEV="${WIN_DEV:-$RATTLE_DIR/build/win-dev}"
DLL_OUT="${DLL_OUT:-$WIN_DEV/antt-facade-win-stage.tar.gz}"
WIN_DLL_NAME="${WIN_DLL_NAME:-antt_facade.dll}"

LIBRARY_CRATES="core,os,access,global,alloc,heap,std"
DO_REBUILD_RUNTIME=0
DO_LINK=0
DO_STAGE_DLL=0

usage() {
    sed -n '2,33p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rebuild-runtime) DO_REBUILD_RUNTIME=1; DO_LINK=1 ;;
        --link-only)       DO_LINK=1 ;;
        --stage-dll)       DO_STAGE_DLL=1 ;;
        --all)             DO_REBUILD_RUNTIME=1; DO_LINK=1; DO_STAGE_DLL=1 ;;
        -h|--help)         usage; exit 0 ;;
        *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

if [[ $DO_REBUILD_RUNTIME -eq 0 && $DO_LINK -eq 0 && $DO_STAGE_DLL -eq 0 ]]; then
    DO_LINK=1
fi

require_file() {
    if [[ ! -e "$1" ]]; then
        echo "error: missing prerequisite: $1" >&2
        exit 1
    fi
}

require_file "$RATTLE_HOST"
require_file "$WIN_DEV"

# Helper: collect .interface and .codegen-interface flags for a crate's deps.
dep_flags() {
    local -n _out=$1
    shift
    _out=()
    local dep
    for dep in "$@"; do
        require_file "$WIN_DEV/$dep.interface"
        require_file "$WIN_DEV/$dep.codegen-interface"
        _out+=(--interface "$dep=$WIN_DEV/$dep.interface")
        _out+=(--codegen-interface "$dep=$WIN_DEV/$dep.codegen-interface")
    done
}

# Recompile a single compiler crate into WIN_DEV using the host compiler.
# Usage: compile_crate NAME ROOT DEP1 DEP2 ...
compile_crate() {
    local name="$1"
    local root="$2"
    shift 2
    local deps=("$@")
    local iflags=()
    local eflags=()
    dep_flags iflags "${deps[@]}"
    local dep
    for dep in "${deps[@]}"; do
        if [[ -f "$WIN_DEV/$dep.export" ]]; then
            eflags+=("$WIN_DEV/$dep.export")
        fi
    done

    echo "==> Rebuilding crate: $name ($root)"
    "$RATTLE_HOST" interface --crate-name "$name" \
        --library-crates "$LIBRARY_CRATES" \
        --output "$WIN_DEV/$name.interface" \
        --codegen-output "$WIN_DEV/$name.codegen-interface" \
        "${iflags[@]}" "$root"

    "$RATTLE_HOST" bodies --crate-name "$name" \
        --library-crates "$LIBRARY_CRATES" \
        --output "$WIN_DEV/$name.bodies" \
        --export-output "$WIN_DEV/$name.export" \
        "${iflags[@]}" "$root"

    "$RATTLE_HOST" object --crate-name "$name" \
        --library-crates "$LIBRARY_CRATES" \
        --output "$WIN_DEV/$name.object" \
        "${iflags[@]}" "$WIN_DEV/$name.bodies" "${eflags[@]}"
}

# Note: for bootstrap (no antt_facade.dll), only link the bootstrap subset of
# objects if a crate list exists; otherwise link all non-rattle-only objects.
link_bootstrap() {
    echo "==> Step 1 (bootstrap trap): relinking host $WIN_DEV/bootstrap"
    local objs=()
    if [[ -f "$WIN_DEV/bootstrap.objects" ]]; then
        while IFS= read -r line; do
            [[ -n "$line" ]] && objs+=("$WIN_DEV/$line")
        done < "$WIN_DEV/bootstrap.objects"
    else
        # Fallback: link all *.object files present in WIN_DEV except rattle.object.
        # Note: if WIN_DEV contains both bootstrap and rattle objects, maintain
        # $WIN_DEV/bootstrap.objects to keep the exact bootstrap link set.
        for f in "$WIN_DEV"/*.object; do
            local base
            base="$(basename "$f")"
            if [[ "$base" != "rattle.object" && "$base" != "hello.object" ]]; then
                objs+=("$f")
            fi
        done
    fi

    # Link the host Linux bootstrap binary carrying the updated Windows runtime
    # and PE32+ emitter. We MUST relink bootstrap FIRST before relinking rattle.exe.
    "$RATTLE_HOST" link --unproved \
        --crate-name bootstrap \
        --output "$WIN_DEV/bootstrap" \
        "${objs[@]}"
    chmod +x "$WIN_DEV/bootstrap"
}

link_rattle_exe() {
    echo "==> Step 2: relinking $WIN_DEV/rattle.exe with newly relinked bootstrap"
    local objs=()
    if [[ -f "$WIN_DEV/rattle.objects" ]]; then
        while IFS= read -r line; do
            [[ -n "$line" ]] && objs+=("$WIN_DEV/$line")
        done < "$WIN_DEV/rattle.objects"
    else
        for f in "$WIN_DEV"/*.object; do
            local base
            base="$(basename "$f")"
            if [[ "$base" != "bootstrap.object" && "$base" != "hello.object" ]]; then
                objs+=("$f")
            fi
        done
    fi

    "$WIN_DEV/bootstrap" link --unproved \
        --target x86_64-windows \
        --win-dll "$WIN_DLL_NAME" \
        --crate-name rattle \
        --output "$WIN_DEV/rattle.exe" \
        "${objs[@]}"
    ls -lh "$WIN_DEV/bootstrap" "$WIN_DEV/rattle.exe"
    echo "  # Native Windows: rattle.exe build --unproved --target x86_64-windows ..."
    echo "  # Cross to macOS: rattle.exe build --unproved --target aarch64-macos ..."
}

stage_antt_facade_dll() {
    echo "==> Staging antt_facade.dll build archive via rattle/bootstrap/win-dll/"
    local stage_dir
    stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/rattle-win-dll.XXXXXX")"
    trap 'rm -rf "$stage_dir"' EXIT

    local win_dll_src="$RATTLE_DIR/bootstrap/win-dll"
    require_file "$win_dll_src/Cargo.toml"
    require_file "$win_dll_src/facade-crate/Cargo.toml"
    require_file "$win_dll_src/src/lib.rs"

    # Generate antt.shims from the compiler's FFI crate if not already cached.
    local shims_file="$WIN_DEV/antt.shims"
    if [[ ! -f "$shims_file" ]]; then
        echo "==> Generating $shims_file"
        local iflags=()
        dep_flags iflags core os access global alloc heap std accepted base encoding goal_lemmas limits pool parallel
        "$RATTLE_HOST" shims --crate-name antt \
            --library-crates "$LIBRARY_CRATES" \
            --output "$shims_file" \
            "${iflags[@]}" "$RATTLE_DIR/compiler/antt/src/lib.rt"
    fi

    mkdir -p "$stage_dir/win-dll/src" "$stage_dir/win-dll/facade-crate"
    cp "$win_dll_src/Cargo.toml" "$stage_dir/win-dll/Cargo.toml"
    cp "$win_dll_src/facade-crate/Cargo.toml" "$stage_dir/win-dll/facade-crate/Cargo.toml"
    cp "$win_dll_src/src/lib.rs" "$stage_dir/win-dll/src/lib.rs"
    cp "$shims_file" "$stage_dir/win-dll/src/antt.shims"

    # Include dereferenced copies of antt/ and compiler/antt-facade/ expected
    # by win-dll/facade-crate/Cargo.toml (../antt and ../facade).
    tar -chf - -C "$REPO_ROOT" antt | tar -xf - -C "$stage_dir/win-dll"
    mkdir -p "$stage_dir/win-dll/facade"
    tar -chf - -C "$RATTLE_DIR/compiler/antt-facade" . | tar -xf - -C "$stage_dir/win-dll/facade"

    tar -czf "$DLL_OUT" -C "$stage_dir" win-dll
    ls -lh "$DLL_OUT"
    echo ""
    echo "On Windows (with Cargo nightly installed):"
    echo "  tar.exe -xzf $(basename "$DLL_OUT")"
    echo "  Set-Location win-dll"
    echo "  cargo +nightly build --release"
    echo "  Copy-Item target\\release\\antt_facade.dll ..\\rattle-win\\antt_facade.dll"
}

if [[ $DO_REBUILD_RUNTIME -eq 1 ]]; then
    # Rebuilding runtime/link/adapters requires any prerequisite .export files
    # to be present in $WIN_DEV (or run from a full stage5-compatible tree).
    compile_crate runtime  "$RATTLE_DIR/compiler/backend/runtime/src/lib.rt" \
        core object assembler base goal_lemmas limits std
    compile_crate link     "$RATTLE_DIR/compiler/backend/link/src/lib.rt" \
        core object base goal_lemmas std_lemmas limits pool std
    compile_crate adapters "$RATTLE_DIR/compiler/backend/abi/ffi/adapters/src/lib.rt" \
        core foreign layout object assembler base encoding goal_lemmas limits mir std
fi

if [[ $DO_LINK -eq 1 ]]; then
    # IMPORTANT (bootstrap trap): ALWAYS relink bootstrap FIRST so that it
    # embeds the updated Windows runtime/PE32+ emitter, then use it to link
    # rattle.exe.
    link_bootstrap
    link_rattle_exe
fi

if [[ $DO_STAGE_DLL -eq 1 ]]; then
    stage_antt_facade_dll
fi

echo "==> Done."
