#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
#
# Reproducible build script for the pure-native macOS ARM64 (Apple Silicon)
# Rattle toolchain:
#   1. Host cross-compiler `rattle-arm64` (from rattle/compiler/backend/aarch64/)
#   2. Self-hosted native `rattle-arm64-mac` (56 crates)
#   3. Native 76-crate `bootstrap-arm64` (no external codesign required)
#   4. Native `rattle-mac` (with unified `--target aarch64-macos` + `dyn` vtables
#      + Darwin `_sysconf` `sched_getaffinity`) linked with
#      `--dylib @loader_path/libantt_facade.dylib --shims <antt.shims>`
#      plus staging archive for building `libantt_facade.dylib` via
#      `rattle/bootstrap/mac-dylib/`.
#
# Prerequisites:
#   - Host Linux x86-64 compiler at rattle/build/rattle
#   - Host object cache for baseline compiler deps (rattle/build/mac-dev/host-objs
#     or rattle/build/stage5)
#   - For --stage-dylib: `rattle/bootstrap/mac-dylib/` Cargo template and a
#     macOS ARM64 Cargo nightly toolchain to compile libantt_facade.dylib.
#
# Usage:
#   ./scripts/build-macos-arm64.sh [--host] [--self-host] [--bootstrap] [--rattle-mac] [--stage-dylib] [--all]
#
# Options:
#   --host         Build Linux host `rattle-arm64` from backend/aarch64/baseline.
#   --self-host    Emit MIR for the 56-crate compiler and build `rattle-arm64-mac`.
#   --bootstrap    Emit MIR for the 76-crate bootstrap and build `bootstrap-arm64`.
#   --rattle-mac   Link `rattle-mac` with `--dylib @loader_path/libantt_facade.dylib`.
#   --stage-dylib  Stage `rattle/bootstrap/mac-dylib/` + `antt/` + `compiler/antt-facade`
#                  + `antt.shims` into a tarball for macOS ARM64 Cargo nightly build.
#   --all          Run all stages above.
#   -h, --help     Show this help text.
#
# Environment overrides:
#   RATTLE_HOST   Path to host rattle binary  (default: rattle/build/rattle)
#   MAC_DEV       Path to mac-dev workspace   (default: rattle/build/mac-dev)
#   DYLIB_PATH    Install name for dylib      (default: @loader_path/libantt_facade.dylib)
#   DYLIB_OUT     Output tarball path         (default: rattle/build/mac-dev/antt-facade-mac-stage.tar.gz)
#   THREADS       Parallelism for rattle      (default: 4)

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RATTLE_DIR="$REPO_ROOT/rattle"
RATTLE_HOST="${RATTLE_HOST:-$RATTLE_DIR/build/rattle}"
MAC_DEV="${MAC_DEV:-$RATTLE_DIR/build/mac-dev}"
HOST_OBJS="${HOST_OBJS:-$MAC_DEV/host-objs}"
DYLIB_PATH="${DYLIB_PATH:-@loader_path/libantt_facade.dylib}"
DYLIB_OUT="${DYLIB_OUT:-$MAC_DEV/antt-facade-mac-stage.tar.gz}"
THREADS="${THREADS:-4}"

LIBRARY_CRATES="core,os,access,global,alloc,heap,std"

DO_HOST=0
DO_SELF_HOST=0
DO_BOOTSTRAP=0
DO_RATTLE_MAC=0
DO_STAGE_DYLIB=0

usage() {
    sed -n '2,39p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --host)        DO_HOST=1 ;;
        --self-host)   DO_SELF_HOST=1 ;;
        --bootstrap)   DO_BOOTSTRAP=1 ;;
        --rattle-mac)  DO_RATTLE_MAC=1 ;;
        --stage-dylib) DO_STAGE_DYLIB=1 ;;
        --all)         DO_HOST=1; DO_SELF_HOST=1; DO_BOOTSTRAP=1; DO_RATTLE_MAC=1; DO_STAGE_DYLIB=1 ;;
        -h|--help)     usage; exit 0 ;;
        *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

if [[ $DO_HOST -eq 0 && $DO_SELF_HOST -eq 0 && $DO_BOOTSTRAP -eq 0 && $DO_RATTLE_MAC -eq 0 && $DO_STAGE_DYLIB -eq 0 ]]; then
    DO_HOST=1
fi

require_file() {
    if [[ ! -e "$1" ]]; then
        echo "error: missing prerequisite: $1" >&2
        exit 1
    fi
}

# Resolve a crate's root .rt file from its Bazel package path (mirrors bootstrap/steps.sh).
crate_root() {
    local pkg="${1%:*}"
    if [[ -f "$RATTLE_DIR/$pkg/src/lib.rt" ]]; then
        echo "$RATTLE_DIR/$pkg/src/lib.rt"
    elif [[ -f "$RATTLE_DIR/$pkg/src/main.rt" ]]; then
        echo "$RATTLE_DIR/$pkg/src/main.rt"
    elif [[ -f "$RATTLE_DIR/build/$pkg/src/lib.rt" ]]; then
        echo "$RATTLE_DIR/build/$pkg/src/lib.rt"
    else
        echo "error: no root source file for crate $1" >&2
        return 1
    fi
}

crate_name() {
    echo "${1##*[/:]}"
}

crate_deps() {
    local pkg="${1%:*}"
    [[ "$pkg" == "library/core" ]] || echo "library/core"
    sed -En 's|^ *(deps = \[)?"//([^"]*).*|\2|p' "$RATTLE_DIR/$pkg/BUILD.bazel" 2>/dev/null || true
}

# Topologically list a crate and all transitive dependencies.
topo_crates() {
    python3 - "$RATTLE_DIR" "$1" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
target = sys.argv[2]
seen = set()
order = []

def deps(pkg):
    pkg = pkg.split(":")[0]
    out = [] if pkg == "library/core" else ["library/core"]
    bf = root / pkg / "BUILD.bazel"
    if bf.exists():
        text = bf.read_text()
        for m in re.finditer(r'^\s*(?:deps = \[)?"//([^"]+)', text, re.M):
            dep = m.group(1).split(":")[0]
            if dep not in out and (root / dep / "BUILD.bazel").exists():
                out.append(dep)
    return out

def visit(pkg):
    pkg = pkg.split(":")[0]
    if pkg in seen:
        return
    seen.add(pkg)
    for d in deps(pkg):
        visit(d)
    order.append(pkg)

visit(target)
for pkg in order:
    print(pkg)
PY
}

# Emit MIR for every crate in the dependency closure of TARGET into OUT_DIR.
emit_mir_closure() {
    local target="$1"
    local out_dir="$2"
    mkdir -p "$out_dir"
    local pkg name root_file dep dep_name
    local -a iflags=()
    while IFS= read -r pkg; do
        name="$(crate_name "$pkg")"
        root_file="$(crate_root "$pkg")"
        iflags=()
        while IFS= read -r dep; do
            [[ -z "$dep" ]] && continue
            dep_name="$(crate_name "$dep")"
            if [[ "$dep_name" != "$name" && -f "$out_dir/$dep_name.interface" ]]; then
                iflags+=(--interface "$dep_name=$out_dir/$dep_name.interface")
                iflags+=(--codegen-interface "$dep_name=$out_dir/$dep_name.codegen-interface")
            fi
        done < <(crate_deps "$pkg")

        if [[ ! -f "$out_dir/$name.mir" || "$root_file" -nt "$out_dir/$name.mir" ]]; then
            echo "  [mir] $name"
            "$RATTLE_HOST" interface --crate-name "$name" \
                --library-crates "$LIBRARY_CRATES" \
                --output "$out_dir/$name.interface" \
                --codegen-output "$out_dir/$name.codegen-interface" \
                "${iflags[@]}" "$root_file"
            "$RATTLE_HOST" mir --crate-name "$name" \
                --library-crates "$LIBRARY_CRATES" \
                --output "$out_dir/$name.mir" \
                "${iflags[@]}" "$root_file"
        fi
    done < <(topo_crates "$target")
}

build_host_rattle_arm64() {
    echo "==> Building host rattle-arm64 from rattle/compiler/backend/aarch64/"
    require_file "$RATTLE_HOST"
    mkdir -p "$MAC_DEV" "$HOST_OBJS"

    # Compile aarch64 encoder/Mach-O crate and baseline MIR compiler crate.
    local deps_iflags=()
    local dep
    for dep in core os access global alloc heap std base encoding limits mir mir_library layout codegen file_header; do
        local src_dir="$HOST_OBJS"
        if [[ ! -f "$src_dir/$dep.interface" && -f "$RATTLE_DIR/build/stage5/$dep.interface" ]]; then
            src_dir="$RATTLE_DIR/build/stage5"
        fi
        require_file "$src_dir/$dep.interface"
        require_file "$src_dir/$dep.codegen-interface"
        deps_iflags+=(--interface "$dep=$src_dir/$dep.interface")
        deps_iflags+=(--codegen-interface "$dep=$src_dir/$dep.codegen-interface")
    done

    "$RATTLE_HOST" interface --crate-name aarch64 \
        --library-crates "$LIBRARY_CRATES" \
        --output "$MAC_DEV/aarch64.interface" \
        --codegen-output "$MAC_DEV/aarch64.codegen-interface" \
        "${deps_iflags[@]}" \
        "$RATTLE_DIR/compiler/backend/aarch64/src/lib.rt"

    "$RATTLE_HOST" bodies --crate-name aarch64 \
        --library-crates "$LIBRARY_CRATES" \
        --output "$MAC_DEV/aarch64.bodies" \
        --export-output "$MAC_DEV/aarch64.export" \
        "${deps_iflags[@]}" \
        "$RATTLE_DIR/compiler/backend/aarch64/src/lib.rt"

    "$RATTLE_HOST" object --crate-name aarch64 \
        --library-crates "$LIBRARY_CRATES" \
        --output "$MAC_DEV/aarch64.object" \
        "${deps_iflags[@]}" \
        "$MAC_DEV/aarch64.bodies"

    local baseline_iflags=("${deps_iflags[@]}"
        --interface "aarch64=$MAC_DEV/aarch64.interface"
        --codegen-interface "aarch64=$MAC_DEV/aarch64.codegen-interface")

    "$RATTLE_HOST" interface --crate-name aarch64_baseline \
        --library-crates "$LIBRARY_CRATES" \
        --output "$MAC_DEV/aarch64_baseline.interface" \
        --codegen-output "$MAC_DEV/aarch64_baseline.codegen-interface" \
        "${baseline_iflags[@]}" \
        "$RATTLE_DIR/compiler/backend/aarch64/baseline/src/lib.rt"

    "$RATTLE_HOST" bodies --crate-name aarch64_baseline \
        --library-crates "$LIBRARY_CRATES" \
        --output "$MAC_DEV/aarch64_baseline.bodies" \
        --export-output "$MAC_DEV/aarch64_baseline.export" \
        "${baseline_iflags[@]}" \
        "$RATTLE_DIR/compiler/backend/aarch64/baseline/src/lib.rt"

    "$RATTLE_HOST" object --crate-name aarch64_baseline \
        --library-crates "$LIBRARY_CRATES" \
        --output "$MAC_DEV/aarch64_baseline.object" \
        "${baseline_iflags[@]}" \
        "$MAC_DEV/aarch64_baseline.bodies" "$MAC_DEV/aarch64.export"

    local main_iflags=("${baseline_iflags[@]}"
        --interface "aarch64_baseline=$MAC_DEV/aarch64_baseline.interface"
        --codegen-interface "aarch64_baseline=$MAC_DEV/aarch64_baseline.codegen-interface")

    "$RATTLE_HOST" bodies --crate-name rattle_arm64 \
        --library-crates "$LIBRARY_CRATES" \
        --output "$MAC_DEV/rattle_arm64.bodies" \
        "${main_iflags[@]}" \
        "$RATTLE_DIR/compiler/backend/aarch64/baseline/src/main.rt"

    "$RATTLE_HOST" object --crate-name rattle_arm64 \
        --library-crates "$LIBRARY_CRATES" \
        --output "$MAC_DEV/rattle_arm64.object" \
        "${main_iflags[@]}" \
        "$MAC_DEV/rattle_arm64.bodies" "$MAC_DEV/aarch64.export" "$MAC_DEV/aarch64_baseline.export"

    local link_objs=("$HOST_OBJS"/*.object "$MAC_DEV/aarch64.object" "$MAC_DEV/aarch64_baseline.object" "$MAC_DEV/rattle_arm64.object")
    "$RATTLE_HOST" link --unproved \
        --crate-name rattle_arm64 \
        --output "$MAC_DEV/rattle-arm64" \
        "${link_objs[@]}"
    chmod +x "$MAC_DEV/rattle-arm64"
    ls -lh "$MAC_DEV/rattle-arm64"
}

build_self_hosted_rattle_arm64_mac() {
    echo "==> Self-hosting rattle-arm64-mac (56 crates)"
    require_file "$MAC_DEV/rattle-arm64"
    local mir_dir="$MAC_DEV/rattle-arm64-mir"
    if [[ ! -d "$mir_dir" ]]; then
        emit_mir_closure "compiler/backend/aarch64/baseline:rattle_arm64" "$mir_dir"
    fi
    "$MAC_DEV/rattle-arm64" --crate-name rattle_arm64 \
        "$mir_dir"/*.mir "$MAC_DEV/rattle-arm64-mac"
    ls -lh "$MAC_DEV/rattle-arm64-mac"
}

build_bootstrap_arm64() {
    echo "==> Building 76-crate native bootstrap-arm64 (embedded ad-hoc LC_CODE_SIGNATURE)"
    require_file "$MAC_DEV/rattle-arm64"
    local mir_dir="$MAC_DEV/bootstrap-mir"
    if [[ ! -d "$mir_dir" ]]; then
        emit_mir_closure "compiler/cli/bootstrap" "$mir_dir"
    fi
    "$MAC_DEV/rattle-arm64" --crate-name bootstrap \
        "$mir_dir"/*.mir "$MAC_DEV/bootstrap-arm64"
    ls -lh "$MAC_DEV/bootstrap-arm64"
}

build_rattle_mac() {
    echo "==> Building native rattle-mac with --dylib $DYLIB_PATH"
    require_file "$MAC_DEV/rattle-arm64"
    local mir_dir="$MAC_DEV/rattle-mir"
    if [[ ! -d "$mir_dir" ]]; then
        emit_mir_closure "compiler/cli/rattle" "$mir_dir"
    fi
    local shims_file="${SHIMS_FILE:-$RATTLE_DIR/build/stage2/antt.shims}"
    if [[ ! -f "$shims_file" ]]; then
        shims_file="$MAC_DEV/antt.shims"
    fi
    require_file "$shims_file"
    "$MAC_DEV/rattle-arm64" --crate-name rattle \
        --dylib "$DYLIB_PATH" \
        --shims "$shims_file" \
        "$mir_dir"/*.mir "$MAC_DEV/rattle-mac"
    ls -lh "$MAC_DEV/rattle-mac"
    echo "  # Usage: ./rattle-mac build --unproved --target aarch64-macos --crate-name app --output app ..."
}

stage_mac_dylib() {
    echo "==> Staging libantt_facade.dylib build archive via rattle/bootstrap/mac-dylib/"
    local mac_dylib_src="$RATTLE_DIR/bootstrap/mac-dylib"
    require_file "$mac_dylib_src/Cargo.toml"
    require_file "$mac_dylib_src/facade-crate/Cargo.toml"
    require_file "$mac_dylib_src/src/lib.rs"

    local stage_dir
    stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/rattle-mac-dylib.XXXXXX")"
    trap 'rm -rf "$stage_dir"' EXIT

    local shims_file="$MAC_DEV/antt.shims"
    if [[ ! -f "$shims_file" ]]; then
        echo "==> Generating $shims_file"
        local iflags=()
        local dep
        for dep in core os access global alloc heap std accepted base encoding goal_lemmas limits pool parallel; do
            local src_dir="$HOST_OBJS"
            [[ ! -f "$src_dir/$dep.interface" && -f "$RATTLE_DIR/build/stage5/$dep.interface" ]] && src_dir="$RATTLE_DIR/build/stage5"
            require_file "$src_dir/$dep.interface"
            iflags+=(--interface "$dep=$src_dir/$dep.interface")
        done
        "$RATTLE_HOST" shims --crate-name antt \
            --library-crates "$LIBRARY_CRATES" \
            --output "$shims_file" \
            "${iflags[@]}" "$RATTLE_DIR/compiler/antt/src/lib.rt"
    fi

    mkdir -p "$stage_dir/mac-dylib/src" "$stage_dir/mac-dylib/facade-crate"
    cp "$mac_dylib_src/Cargo.toml" "$stage_dir/mac-dylib/Cargo.toml"
    cp "$mac_dylib_src/facade-crate/Cargo.toml" "$stage_dir/mac-dylib/facade-crate/Cargo.toml"
    cp "$mac_dylib_src/src/lib.rs" "$stage_dir/mac-dylib/src/lib.rs"
    cp "$shims_file" "$stage_dir/mac-dylib/src/antt.shims"

    # Dereference symlinks so extraction works identically across platforms.
    tar -chf - -C "$REPO_ROOT" antt | tar -xf - -C "$stage_dir/mac-dylib"
    mkdir -p "$stage_dir/mac-dylib/facade"
    tar -chf - -C "$RATTLE_DIR/compiler/antt-facade" . | tar -xf - -C "$stage_dir/mac-dylib/facade"

    tar -czf "$DYLIB_OUT" -C "$stage_dir" mac-dylib
    ls -lh "$DYLIB_OUT"
    echo ""
    echo "On macOS ARM64 (with Cargo nightly installed):"
    echo "  tar -xzf $(basename "$DYLIB_OUT")"
    echo "  cd mac-dylib"
    echo "  cargo +nightly build --release"
    echo "  cp target/release/libantt_facade.dylib ../libantt_facade.dylib"
    echo "  # Place libantt_facade.dylib beside rattle-mac (matched by @loader_path/libantt_facade.dylib)"
    echo "  # Usage tip: run native bootstrap-arm64 with --threads $THREADS"
}

[[ $DO_HOST -eq 1 ]]        && build_host_rattle_arm64
[[ $DO_SELF_HOST -eq 1 ]]   && build_self_hosted_rattle_arm64_mac
[[ $DO_BOOTSTRAP -eq 1 ]]   && build_bootstrap_arm64
[[ $DO_RATTLE_MAC -eq 1 ]]  && build_rattle_mac
[[ $DO_STAGE_DYLIB -eq 1 ]] && stage_mac_dylib

echo "==> Done."
