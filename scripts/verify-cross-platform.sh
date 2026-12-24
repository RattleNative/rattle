#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
#
# Automated cross-platform regression verification for the pure-native Rattle
# compiler toolchain (Linux x86-64 static-pie, Windows x86-64 PE32+, and
# macOS ARM64 self-signed Mach-O).
#
# Usage:
#   ./scripts/verify-cross-platform.sh [OPTIONS]
#
# Options:
#   --rattle-linux <path>     Path to Linux static-pie rattle binary
#                             (default: rattle/build/linux-static/rattle-linux,
#                              falling back to rattle/build/win-dev/rattle-linux
#                              or rattle/build/rattle).
#   --win-host <ssh_host>     Optional SSH host to execute the cross-compiled
#                             Windows x86-64 PE32+ executable.
#   --mac-host <ssh_host>     Optional SSH host to execute the cross-compiled
#                             macOS ARM64 Mach-O binaries (zero codesign).
#   --mac-rattle <path>       Optional path to native rattle-mac on --mac-host;
#                             when set, compiles the same smoke program natively
#                             with -O3 and asserts 0 opcode diffs vs cross-compile.
#   -h, --help                Show this help text.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RATTLE_LINUX=""
WIN_HOST=""
MAC_HOST=""
MAC_RATTLE=""

usage() {
    sed -n '2,23p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rattle-linux)
            RATTLE_LINUX="${2:-}"
            shift 2
            ;;
        --win-host)
            WIN_HOST="${2:-}"
            shift 2
            ;;
        --mac-host)
            MAC_HOST="${2:-}"
            shift 2
            ;;
        --mac-rattle)
            MAC_RATTLE="${2:-}"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ -z "$RATTLE_LINUX" ]]; then
    for cand in \
        "$REPO_ROOT/rattle/build/linux-static/rattle-linux" \
        "$REPO_ROOT/rattle/build/win-dev/rattle-linux" \
        "$REPO_ROOT/rattle/build/rattle"; do
        if [[ -x "$cand" ]]; then
            RATTLE_LINUX="$cand"
            break
        fi
    done
fi

if [[ -z "$RATTLE_LINUX" || ! -x "$RATTLE_LINUX" ]]; then
    echo "error: Linux rattle binary not found or not executable: ${RATTLE_LINUX:-<none>}" >&2
    exit 1
fi

TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/rattle-xplat.XXXXXX")"
WIN_REMOTE_DIR=""
MAC_REMOTE_DIR=""

cleanup() {
    rm -rf "$TMPDIR"
    if [[ -n "$WIN_REMOTE_DIR" && -n "$WIN_HOST" ]]; then
        ssh "$WIN_HOST" "powershell -NoProfile -Command \"Remove-Item -Recurse -Force '$WIN_REMOTE_DIR' -ErrorAction SilentlyContinue\"" >/dev/null 2>&1 || true
    fi
    if [[ -n "$MAC_REMOTE_DIR" && -n "$MAC_HOST" ]]; then
        ssh "$MAC_HOST" "rm -rf '$MAC_REMOTE_DIR'" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

echo "==> Using Linux compiler: $RATTLE_LINUX"

# 1. Verify static-pie ELF if readelf is available.
if command -v readelf >/dev/null 2>&1; then
    if readelf -l "$RATTLE_LINUX" | grep -q 'INTERP'; then
        echo "note: $RATTLE_LINUX has a PT_INTERP segment (dynamically linked)"
    else
        echo "PASS: static-pie ELF check (no PT_INTERP)"
    fi
fi

# 2. Write a self-contained pure Rattle smoke program exercising:
#    - 64-bit checked add/sub/mul
#    - wrapping shift + xor (scramble-style)
#    - IEEE-754 f64 arithmetic + saturating float-to-int cast
#    - expected exit code: 42
SMOKE_SRC="$TMPDIR/smoke.rt"
cat > "$SMOKE_SRC" <<'EOF'
fn stir(n: u64) -> u64 {
    let m = n ^ (n >> 32);
    let low = m & 0xffff;
    low * 0x10001
}

fn check_math(a: i64, b: i64, c: f64) -> i64 {
    let p = a * b;
    let q = p + 10;
    let r = q - 3;
    let s = (c * 2.0) as i64;
    let h = stir(0x1234_5678_9abc_def0);
    if h != 0 && r == 49 && s == 42 {
        42
    } else {
        1
    }
}

pub fn main() -> u8 {
    let v = check_math(6, 7, 21.0);
    v as u8
}
EOF

# 3. Compile & verify Linux x86-64 native binary.
echo "==> Compiling x86_64-linux native smoke binary"
"$RATTLE_LINUX" build --unproved --crate-name smoke \
    --target x86_64-linux \
    --output "$TMPDIR/smoke-linux" \
    "smoke=$SMOKE_SRC"
chmod +x "$TMPDIR/smoke-linux"
set +e
"$TMPDIR/smoke-linux"
rc_linux=$?
set -e
if [[ "$rc_linux" -ne 42 ]]; then
    echo "FAIL: x86_64-linux smoke exited $rc_linux (expected 42)" >&2
    exit 1
fi
echo "PASS: x86_64-linux native execution (exit 42)"

# 4. Cross-compile & inspect Windows x86-64 PE32+ executable.
echo "==> Cross-compiling x86_64-windows PE32+ smoke binary"
"$RATTLE_LINUX" build --unproved --crate-name smoke \
    --target x86_64-windows \
    --output "$TMPDIR/smoke.exe" \
    "smoke=$SMOKE_SRC"
python3 - "$TMPDIR/smoke.exe" <<'PY'
import struct, sys
data = open(sys.argv[1], "rb").read()
assert data[:2] == b"MZ", "missing MZ header"
pe_off = struct.unpack_from("<I", data, 0x3C)[0]
assert data[pe_off:pe_off+4] == b"PE\x00\x00", "missing PE signature"
machine = struct.unpack_from("<H", data, pe_off + 4)[0]
assert machine == 0x8664, f"unexpected COFF machine: 0x{machine:x}"
print(f"PASS: PE32+ x86-64 header valid ({len(data)} bytes)")
PY

# 5. Cross-compile & inspect macOS ARM64 Mach-O executables (dev + -O3).
echo "==> Cross-compiling aarch64-macos Mach-O smoke binaries (dev + -O3)"
"$RATTLE_LINUX" build --unproved --crate-name smoke \
    --target aarch64-macos \
    --output "$TMPDIR/smoke-mac-dev" \
    "smoke=$SMOKE_SRC"
"$RATTLE_LINUX" build --unproved -O3 --crate-name smoke \
    --target aarch64-macos \
    --output "$TMPDIR/smoke-mac-o3" \
    "smoke=$SMOKE_SRC"
python3 - "$TMPDIR/smoke-mac-dev" "$TMPDIR/smoke-mac-o3" <<'PY'
import struct, sys
for path in sys.argv[1:]:
    data = open(path, "rb").read()
    magic, cputype, _, _, ncmds, _ = struct.unpack_from("<IIIIII", data, 0)
    assert magic == 0xFEEDFACF, f"{path}: bad Mach-O magic 0x{magic:x}"
    assert cputype == 0x0100000C, f"{path}: bad cputype 0x{cputype:x}"
    off = 32
    has_sig = False
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd == 0x1D:
            has_sig = True
            break
        off += cmdsize
    assert has_sig, f"{path}: missing LC_CODE_SIGNATURE"
    print(f"PASS: Mach-O ARM64 self-signed valid ({path.split('/')[-1]}, {len(data)} bytes)")
PY

# 6. Optional Windows remote execution.
if [[ -n "$WIN_HOST" ]]; then
    echo "==> Executing smoke.exe on Windows host: $WIN_HOST"
    WIN_REMOTE_DIR="rattle-xplat-$$"
    ssh "$WIN_HOST" "powershell -NoProfile -Command \"New-Item -ItemType Directory -Force -Path '$WIN_REMOTE_DIR' | Out-Null\""
    scp -q "$TMPDIR/smoke.exe" "$WIN_HOST:$WIN_REMOTE_DIR/smoke.exe"
    rc_win="$(ssh "$WIN_HOST" "powershell -NoProfile -Command - " <<EOF
\$p = Start-Process -FilePath "\$PWD\\$WIN_REMOTE_DIR\\smoke.exe" -Wait -PassThru -NoNewWindow
Write-Output \$p.ExitCode
EOF
)"
    rc_win="$(echo "$rc_win" | tr -d '[:space:]')"
    if [[ "$rc_win" != "42" ]]; then
        echo "FAIL: x86_64-windows smoke exited '$rc_win' (expected 42)" >&2
        exit 1
    fi
    echo "PASS: x86_64-windows remote execution (exit 42)"
fi

# 7. Optional macOS remote execution (zero codesign) + native opcode parity.
if [[ -n "$MAC_HOST" ]]; then
    echo "==> Executing aarch64-macos smoke binaries on macOS host: $MAC_HOST"
    MAC_REMOTE_DIR="/tmp/rattle-xplat-$$"
    ssh "$MAC_HOST" "rm -rf '$MAC_REMOTE_DIR' && mkdir -p '$MAC_REMOTE_DIR'"
    scp -q "$TMPDIR/smoke-mac-dev" "$MAC_HOST:$MAC_REMOTE_DIR/smoke-mac-dev"
    scp -q "$TMPDIR/smoke-mac-o3" "$MAC_HOST:$MAC_REMOTE_DIR/smoke-mac-o3"
    ssh "$MAC_HOST" "chmod +x '$MAC_REMOTE_DIR/smoke-mac-dev' '$MAC_REMOTE_DIR/smoke-mac-o3'"
    for bin in smoke-mac-dev smoke-mac-o3; do
        set +e
        ssh "$MAC_HOST" "'$MAC_REMOTE_DIR/$bin'"
        rc_mac=$?
        set -e
        if [[ "$rc_mac" -ne 42 ]]; then
            echo "FAIL: aarch64-macos $bin exited $rc_mac (expected 42)" >&2
            exit 1
        fi
        echo "PASS: aarch64-macos $bin remote execution with zero codesign (exit 42)"
    done

    if [[ -n "$MAC_RATTLE" ]]; then
        echo "==> Checking -O3 opcode parity: Linux->macOS cross vs macOS native"
        scp -q "$SMOKE_SRC" "$MAC_HOST:$MAC_REMOTE_DIR/smoke.rt"
        ssh "$MAC_HOST" "$MAC_RATTLE build --unproved -O3 --crate-name smoke --target aarch64-macos --output '$MAC_REMOTE_DIR/smoke-native-o3' 'smoke=$MAC_REMOTE_DIR/smoke.rt'"
        ssh "$MAC_HOST" "python3 - '$MAC_REMOTE_DIR/smoke-mac-o3' '$MAC_REMOTE_DIR/smoke-native-o3' <<'PY'
import subprocess, sys
def opcodes(path):
    p = subprocess.run(['otool', '-tvV', path], capture_output=True, text=True, check=True)
    ops = []
    for line in p.stdout.splitlines():
        parts = line.split('\t', 2)
        if len(parts) >= 2 and parts[0].startswith('0000'):
            ops.append(parts[1] + ('\t' + parts[2] if len(parts) > 2 else ''))
    return ops
c = opcodes(sys.argv[1])
n = opcodes(sys.argv[2])
assert len(c) == len(n), f'instruction count mismatch: cross={len(c)} native={len(n)}'
diffs = [(i, c[i], n[i]) for i in range(len(c)) if c[i] != n[i]]
assert not diffs, f'{len(diffs)} opcode diffs (first: {diffs[:5]})'
print(f'PASS: 0 opcode diffs across {len(c)} AArch64 instructions (cross == native)')
PY"
    fi
fi

echo "==> All cross-platform checks PASSED"
