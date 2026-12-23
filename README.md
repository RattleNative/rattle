# Rattle

Research preview. Not maintained and not accepting contributions.

> [!WARNING]
> Rattle is not security audited, so it should not be used for deployment or verification of untrusted or malicious code.

## RattleNative: Cross-Platform Native Ports

[`RattleNative/rattle`](https://github.com/RattleNative/rattle) is a fork of [`anthropics/rattle`](https://github.com/anthropics/rattle) adding pure-native, self-contained Windows x86-64 and macOS ARM64 (Apple Silicon) targets ("Route B"): no LLVM, no external assembler or linker, and no external `codesign` tool.

| Platform | Native Architecture | Key Components |
|---|---|---|
| **Linux x86-64** | Static-pie ELF64 (musl + AnTT, zero `.so` deps), unified multi-target cross-compiler (`x86_64-linux`, `x86_64-windows`, `aarch64-macos`) | Prebuilt in [`v0.10.0-preview` Releases](https://github.com/RattleNative/rattle/releases/tag/v0.10.0-preview) |
| **Windows x86-64** | PE32+ emission + Win64 ABI + native runtime + `antt_facade.dll` FFI | [`rattle/compiler/backend/link/src/pe.rt`](rattle/compiler/backend/link/src/pe.rt), [`rattle/compiler/backend/runtime/src/windows.rt`](rattle/compiler/backend/runtime/src/windows.rt), [`rattle/compiler/backend/abi/ffi/adapters/src/windows.rt`](rattle/compiler/backend/abi/ffi/adapters/src/windows.rt), [`rattle/bootstrap/win-dll/`](rattle/bootstrap/win-dll/) |
| **macOS ARM64** | AArch64 encoder + 16 KiB Mach-O 64-bit + multi-dylib `LC_DYLD_CHAINED_FIXUPS` + embedded ad-hoc `LC_CODE_SIGNATURE` (pure-Rattle SHA-256) + `libantt_facade.dylib` FFI | [`rattle/compiler/backend/aarch64/src/`](rattle/compiler/backend/aarch64/src/), [`rattle/compiler/backend/aarch64/baseline/`](rattle/compiler/backend/aarch64/baseline/), [`rattle/bootstrap/mac-dylib/`](rattle/bootstrap/mac-dylib/) |

### Verified Milestones

- **Windows x86-64 (Phase 1 M1–M7)**:
  - Ported AnTT to Windows and implemented PE32+ output and Win64 runtime support (`bootstrap.exe`).
  - Added `rattle.exe` + `antt_facade.dll` FFI integration and Win64 filesystem/process syscalls (`FILE_FLAG_BACKUP_SEMANTICS`, `sys_mkdir`, `sys_open`, `sys_stat`, `sys_rename`, `sys_unlink`, `sys_rmdir`).
  - Verified the full 42-library AnTT proof pipeline (`RattleLinuxHost` / `:linux_logic`) and multi-crate `interface` → `contracts` → `theorem` → `typing` → `verdict --mir` + `mir` / `interpret` (`returned 42`) natively on Windows 11 x64.
  - Verified native `rattle.exe build --unproved --target x86_64-windows` across a 9-program practical suite on Windows 11 x64 (full `core` → `os` → `access` → `global` → `alloc` → `heap` → `std` → program builds in ~1.24–1.31 s each, zero missing Win64 syscalls, 9/9 passed):
    - `tests/first_programs`: `bank` (132 KiB, 1303 ms build, 36 ms run), `rpn` (156 KiB, 1308 ms, 34 ms), `settings_parser` (140 KiB, 1304 ms, 37 ms), `fraction_arithmetic` (156 KiB, 1289 ms, 34 ms), and `word_frequency` (160 KiB, 1313 ms, 22 ms) — all exited 0 with exact `expected.txt` output match.
    - `tests/programs` (pure Rattle with contracts & stdio/filesystem syscalls): `cat` (60 KiB, 1242 ms, exit 0, 24 B stdin→stdout match), `head` (96 KiB, 1256 ms, exit 0, 11 B first-line match), `cp` (96 KiB, 1253 ms, exit 1 on missing `in`, exit 0 on 28 B `in`→`out` match), and `save` (92 KiB, 1244 ms, exit 0, 24 B stdin→`out` match).
  - **Phase 1 M6**: Added `Unlinked::link_windows`, direct `rattle.exe verdict --target x86_64-windows` (verified fresh multi-crate proof pipeline → `app-proved.exe`, 57,344 B, `exit 42`, `17.40 s`), Windows `-O3` (`rattle.exe build -O3 --unproved --target x86_64-windows` on `bank`, `6.06 s`, 147,456 B, exact `expected.txt` match), and **4/4 multi-threaded concurrency suite** (`counter` exit 200 / 110,592 B, `forks` exit 3 / 106,496 B, `mutex` exit 0 / exact output / 122,880 B, `dekker` exit 0 / 98,304 B).
  - **Phase 1 M7 (Flagship `zlib` `faster` variant, 19 crates)**:
    - Dev builds: `round_trip` (`1.77 s`, 167,936 B, levels `0..=10` exit 0), `compress` (`1.43 s`, 151,552 B, **11.61 MiB/s**, 1 MiB → 3,657 B), `decompress` (`1.38 s`, 114,688 B, **23.01 MiB/s**, exact SHA-256).
    - `-O3` builds: `round_trip` (`2.42 s`, 253,952 B, levels `0..=10` exit 0), `compress` (`2.34 s`, 233,472 B, **15.18 MiB/s**, 1 MiB → 3,657 B), `decompress` (`1.89 s`, 135,168 B, **17.06 MiB/s**, exact SHA-256).
    - Verified bidirectional RFC 1950/1951 interoperability with Python `zlib.decompress` and `zlib.compress` (`sha256=e5a43455616a6040`).
  - **Phase 1 M8 (Flagship `examples/ray_tracer`: `demo` + `claim`, multi-threaded FP + SIMD)**:
    - Dev & `-O3` builds succeed cleanly (`demo-dev.exe` 835,584 B / `claim-dev.exe` 258,048 B; `demo-o3.exe` 933,888 B / `claim-o3.exe` 229,376 B).
    - Bit-identical PPM outputs across `dev` and `-O3`: `plain stairs 16x9` (`mean=78`, `sha=8380e05328a2`), `fast stairs 16x9` (`mean=78`, `sha=dd03bcb2cc1d`), `save stairs 16x9 | claim` (`mean=78`, `sha=dd03bcb2cc1d`), `fast stairs 64x36` (`mean=74`, `sha=596f4d49875d`, `0.364 s` dev / `0.359 s` `-O3`), `fast desk 16x9` (`mean=78`, `sha=085953fad435`), and `fast desk 64x36` (`mean=72`, `sha=bc4444ab0945`, `16.684 s` dev / `8.855 s` `-O3`, **1.88× speedup**).
  - **Phase 1 M9 (Native Windows `\` Paths)**:
    - Normalized `\` and `/` path separators across module loading and source handling ([`rattle/compiler/driver/src/modules/paths.rt`](rattle/compiler/driver/src/modules/paths.rt), [`rattle/compiler/driver/src/modules.rt`](rattle/compiler/driver/src/modules.rt), [`rattle/compiler/driver/src/modules/again.rt`](rattle/compiler/driver/src/modules/again.rt), [`rattle/compiler/cli/rattle/src/build/sources.rt`](rattle/compiler/cli/rattle/src/build/sources.rt)); verified `rattle.exe build` with native `C:\...` backslash paths on `bank` (`exit 0`, exact `expected.txt` match).
- **macOS ARM64 (Phase 2 M1–M7)**:
  - Implemented the native AArch64 instruction encoder, 16 KiB Mach-O emitter with multi-dylib `LC_DYLD_CHAINED_FIXUPS`, and embedded ad-hoc `LC_CODE_SIGNATURE` via pure-Rattle SHA-256 (no `codesign`).
  - Built the native AArch64 baseline MIR compiler (`rattle-arm64`) and full Darwin ARM64 runtime (TLS, dyld args, static init fixups, detached pthreads, ulock wait/wake, stat/errno/openat/`getdirentries64`/`nanosleep`/`getpid`/`_sysconf` `sched_getaffinity` translation, `dyn` trait vtables, scalar SIMD fallback, 128-bit arithmetic and `Wide` intrinsics, FP ops, `±4 GiB` `ADRP+ADD+BLR` long calls), passing `std_full.rt` natively without `codesign`.
  - Verified full Apple Silicon native end-to-end compilation (Phase 2 M3): self-hosted `rattle-arm64-mac` (56 crates, 2.7 MB) and 76-crate `bootstrap-arm64` (50 MB, `--threads 4`) compiled `core` → `os` → `access` → `global` → `alloc` → `heap` → `std` → `std_full.rt` natively on macOS ARM64 into a 533 KiB self-signed Mach-O that passed all checks (`heap: ok`, `threads: total=2000`, `arg=hello-arg`, `fs: ok`, exit 0) with zero `codesign` or external tools.
  - Verified full native `rattle-mac` + `libantt_facade.dylib` AnTT proof pipeline (Phase 2 M4): built `libantt_facade.dylib` offline (44 MB, 141 `rattle_shim_*` exports) and `rattle-mac` (137 MB, 136 dylib imports, zero `Branch26` overflows) with Darwin AAPCS64 C FFI (including slice splitting across `X7`/`[SP+0]` and natural-aligned stack packing), passing `--help`, all 42 `:linux_logic` libraries (`5.32 s`), and multi-crate `interface` → `contracts` → `theorem` → `typing` → `verdict --mir` + `mir` / `interpret` (`returned 42`) natively on Apple Silicon macOS with zero `codesign`.
  - Unified `--target aarch64-macos` into `rattle build --unproved` (Phase 2 M5), wired AArch64 `dyn` vtables (`Rvalue::TablePointer`, `FromTable`/`TablePart`, dynamic `SizeFrom`/`AlignFrom`/`IsSame`/method dispatch) and Darwin `_sysconf(58)` `sched_getaffinity` for automatic multi-core parallelism (~3.8× faster builds: ~85 s → ~22 s), and passed:
    - **9/9 practical programs on Apple Silicon macOS** via one-shot `rattle-mac build --unproved --target aarch64-macos` (zero `codesign`): `bank` (484 KiB, 23.23 s build, 204 ms run), `rpn` (597 KiB, 22.13 s, 216 ms), `settings_parser` (565 KiB, 22.16 s, 210 ms), `fraction_arithmetic` (565 KiB, 22.10 s, 204 ms), `word_frequency` (677 KiB, 22.19 s, 209 ms), `cat` (49 KiB, 21.85 s, 190 ms), `head` (339 KiB, 22.12 s, 225 ms), `cp` (307 KiB, 22.03 s, 203 ms, 13,893 B match), and `save` (290 KiB, 21.92 s, 200 ms, 15,500 B match).
    - **Cross-compilation Windows x86-64 → macOS ARM64**: `rattle.exe build --unproved --target aarch64-macos` compiled `bank` (`dyn std::error::Error`) directly on Windows 11 x64 into a 484 KiB self-signed Mach-O that executed directly on Apple Silicon macOS (`exit 0`, 258 ms, exact `expected.txt` match, zero `codesign`).
  - **Phase 2 M6**:
    - **AArch64 compact codegen** (`LDUR`/`STUR`, `LDP`/`STP`, and direct 4-byte `BL` with automatic >120 MiB fallback to `ADRP+ADD+BLR`): shrank `rattle-mac` from 137.2 MiB → **127.3 MiB** (`__text` 135.5 → 125.7 MiB, `OOB BL=0, OOB B=0`), `bank` from 484 → **436 KiB** (`-9.9%`, `21.81 s` from-source build, `193.8 ms` run), `rpn` from 597 → **532 KiB** (`-10.9%`), and `word_frequency` from 677 → **613 KiB** (`-9.5%`, `196.4 ms` run).
    - **Direct `rattle verdict --target aarch64-macos`**: emits self-signed Apple Silicon Mach-O directly from verified AnTT theorems (`1.29–2.74 s`, 49 KiB, `exit 42`, zero `codesign`).
    - **Prebuilt stdlib (`.rti`/`.rtc`/`.rtb`)**: building `core..std` once reduces incremental user builds by **~18–19.5×** (`bank`: `21.81 s` → **`1.12 s`**, `rpn`: `22.13 s` → **`1.23 s`**).
    - **4/4 multi-threaded concurrency suite** on Apple Silicon macOS (zero `codesign`): `counter` (`1.06 s` build, `164.6 ms` run, 290 KiB, exit 200), `forks` (`1.02 s`, `198.0 ms`, 258 KiB, exit 3), `mutex` (`1.14 s`, `196.9 ms`, 403 KiB, exit 0, exact output), `dekker` (`1.03 s`, `196.3 ms`, 258 KiB, exit 0).
  - **Phase 2 M7 (Compact Codegen v2 Direct `BL` + Flagship `zlib`)**:
    - Eliminated redundant call staging (`emit_call` fast path + direct `[SP, #off]` loads/stores), streamlined `Rvalue::Operand` moves (`STUR XZR`, `LDUR+STUR`, `LDP+STP`), and used `STUR` in `emit_prologue`, dropping `rattle-mac` below the 120 MiB `Branch26` threshold so all **643,029 calls use direct 4-byte `BL`**:
      - `rattle-mac`: 137.2 MiB → 127.3 MiB → **103.4 MiB** (`__text` 135.5 → 125.7 → **102.0 MiB**, **`-24.6%` / `-33.8 MiB`**, `OOB BL=0, OOB B=0`).
      - `bank`: 484 → 436 → **387 KiB** (`-20.0%`), `counter`: 290 → **258 KiB**, `mutex`: 403 → **355 KiB**, `verdict --target aarch64-macos`: **`1.28 s`** / 49 KiB / `exit 42`.
    - Added scalar-SIMD `EachLane` casts (`Cast`/`TruncatingCast`/`BitCast`), shifts (`Shl`/`Shr`), `Min`/`Max`, and unsigned saturating `Add`/`Sub`.
  - **Phase 2 M8 (AArch64 Float Cast & SIMD Fix, Exact `zlib` Ratio, `ray_tracer`, 3-Platform `v0.4.0-preview`)**:
    - Fixed AArch64 `Rvalue::Cast` / `TruncatingCast` in [`rattle/compiler/backend/aarch64/baseline/src/lower.rt`](rattle/compiler/backend/aarch64/baseline/src/lower.rt) so IEEE-754 float conversions (`SCVTF`/`UCVTF`/`FCVT`/`FCVTZS`/`FCVTZU`) run for all `as` casts (separating `Rvalue::BitCast` as raw bit copy).
    - Added scalar-SIMD float `EachLane` (`Binary`, `Unary`, `MulAdd`, float/int/saturating casts), float `AllOnesIf`, `Shuffle`, `GetLane`, `SetLane`, `LaneIndices`, `ToBools`, `Swizzle`, `ShuffleBy`, `Fold`, `MaskedLoad`, and `MaskedStore`.
    - **Flagship `zlib` (`faster` variant, 19 crates) on Apple Silicon macOS (zero `codesign`)**: level-6 1 MiB output dropped from `636,915 B (60.74%)` → **exact `3,657 B (0.35%)`** matching Windows x86-64 and Python `zlib` (110 KiB levels `6..=10`: `62,051 B` → `401 B`); `compress` throughput `0.70 → 1.14 MiB/s`, `decompress` `0.69 → 3.33 MiB/s` (**4.8× faster**), exact SHA-256 (`e5a43455616a6040`), bidirectional Python interop OK.
    - **Flagship `examples/ray_tracer` (`demo` 2.0 MiB, `claim` 678 KiB) on Apple Silicon macOS (zero `codesign`)**: **bit-identical SHA-256 match with Windows x86-64** on all four `stairs` renders: `plain stairs 16x9` (`mean=78`, `sha=8380e05328a2`, `3.727 s`), `fast stairs 16x9` (`mean=78`, `sha=dd03bcb2cc1d`, `0.528 s`), `save stairs 16x9 | claim` (`mean=78`, `sha=dd03bcb2cc1d`, `0.781 s`), and `fast stairs 64x36` (`mean=74`, `sha=596f4d49875d`, `5.396 s`). (`fast desk 16x9` exceeded 120 s in unoptimized AArch64 baseline during BVH construction over millions of shapes.)
    - **Unified 3-platform prebuilt release ([`v0.4.0-preview`](https://github.com/RattleNative/rattle/releases/tag/v0.4.0-preview))**: adds single-file `x86_64-linux` static-pie prebuilt (111 MiB, zero `.so` deps; cross-compiles `x86_64-linux`, `x86_64-windows` PE32+, and `aarch64-macos` Mach-O arm64 from one binary) alongside `x86_64-windows` and `aarch64-macos`.
  - **Phase 2 M9 (`-O3 --target aarch64-macos`, `LDP`/`STP` & `[SP, #uimm12]` Fast Path, Self-Hosted `-O3`, `v0.5.0-preview`)**:
    - Wired Rattle's target-independent whole-program MIR optimizer (`backend::optimize_mir` in [`rattle/compiler/backend/build/src/lib.rt`](rattle/compiler/backend/build/src/lib.rt)) into `--target aarch64-macos` when building with `-O3` ([`rattle/compiler/cli/rattle/src/build.rt`](rattle/compiler/cli/rattle/src/build.rt), [`rattle/compiler/cli/rattle/src/build/whole.rt`](rattle/compiler/cli/rattle/src/build/whole.rt)).
    - Upgraded AArch64 baseline copy/zero emission to 16-byte `LDP`/`STP` unrolled sequences & loops in [`lower.rt`](rattle/compiler/backend/aarch64/baseline/src/lower.rt) and [`runtime.rt`](rattle/compiler/backend/aarch64/baseline/src/runtime.rt), and added a 1-instruction `[SP, #uimm12]` local load/store fast path — shrinking `rattle-mac` from 137.2 MiB → 103.4 MiB → **91.4 MiB** (`-33.4%`).
    - Fixed `Statement::Switch` `WithStorage` stack-slot traversal ordering mismatch between [`abi.rt`](rattle/compiler/backend/aarch64/baseline/src/abi.rt) (`scan_storage`) and [`lower.rt`](rattle/compiler/backend/aarch64/baseline/src/lower.rt) (`emit_stmt`), and added compile-time slot bounds/size checks, enabling full **self-hosted `rattle-mac build -O3`** on Apple Silicon macOS (zero `codesign`).
    - **Self-hosted `zlib` (`faster` variant, 19 crates, 1 MiB level-6, exact `3,134 B` / `0.30%`, SHA-256 `7b24e833a5f25b7d`, Python interop OK)**: M8 dev `1.09 / 18.15 MiB/s` → M9 dev `2.10 / 43.00 MiB/s` → **M9 `-O3` `15.05 MiB/s` compress (`0.066 s`, `13.8×`) / `171.67 MiB/s` decompress (`0.006 s`, `9.5×`)**.
    - **Self-hosted `examples/ray_tracer` (`demo-o3` 3.4 MiB, `claim-o3` 1.1 MiB, zero `codesign`)**: bit-identical SHA-256 match with Windows x86-64 across all four `stairs` renders: `plain stairs 16x9` (`0.611 s`, `6.1×` vs M8, `mean=78`, `sha=8380e05328a2`), `fast stairs 16x9` (`0.045 s`, `11.7×`, `mean=78`, `sha=dd03bcb2cc1d`), `save stairs 16x9 | claim` (`0.344 s`, `2.3×`, `mean=78`, `sha=dd03bcb2cc1d`), and `fast stairs 64x36` (`0.148 s`, `36.5×` vs M8 and `2.4×` faster than Windows `-O3`, `mean=74`, `sha=596f4d49875d`). (`fast desk 16x9` timed out at 120 s without crashing.)
    - **Unified 3-platform prebuilt release ([`v0.5.0-preview`](https://github.com/RattleNative/rattle/releases/tag/v0.5.0-preview))**: `x86_64-linux` static-pie (`110.3 MiB`), `x86_64-windows` (`40.8 MiB` + `antt_facade.dll`), and `aarch64-macos` (`91.4 MiB` + `libantt_facade.dylib`), with `SHA256SUMS.txt`.
  - **Phase 2 M10 (AArch64 Register Allocation `X19`–`X26`/`D8`–`D15` + `D16`–`D31` Write-Back FP Cache, Full `desk` Scene Pass, `v0.6.0-preview`)**:
    - Added loop-weighted callee-saved register allocation (`X19`–`X26` and `D8`–`D15`, preserving TLS `X28`) with single-def/single-block temporary analysis in [`abi.rt`](rattle/compiler/backend/aarch64/baseline/src/abi.rt) and direct reg-to-reg FP/int paths in [`lower.rt`](rattle/compiler/backend/aarch64/baseline/src/lower.rt).
    - Added a 16-slot caller-saved **`D16`–`D31` write-back FP register cache** with dead-temp spill elision and zero-instruction `Rvalue::Operand` / `UnaryOp::Canonical` register renaming — shrinking `rattle-mac` below 90 MiB (**137.2 → 103.4 → 91.4 → 89.9 MiB**, **`-34.4%`**) and `demo-o3` from 3.6 → **2.9 MiB** (`-19.4%`).
    - **Warm `zlib` (`faster` variant, 19 crates, 1 MiB level-6, exact `3,134 B` / `0.30%`, SHA-256 `7b24e833a5f25b7d`, Python interop OK)**: M8 dev `1.10 / 18.82 MiB/s` → M9 dev `2.10 / 42.74 MiB/s` → M10 dev **`2.89 / 57.70 MiB/s`** (with `weight >= 4` temp threshold; `-O3` reaches **`17.44 MiB/s` compress / `175.06 MiB/s` decompress**, surpassing Windows `-O3` on both compress `15.18` and decompress `17.06 MiB/s`).
    - **Self-hosted `examples/ray_tracer` (`demo-o3` 2.9 MiB, `claim-o3` 1.1 MiB, zero `codesign`) — 7/7 checks pass with bit-identical SHA-256 match with Windows x86-64**: `plain stairs 16x9` (`0.562 s`, `mean=78`, `sha=8380e05328a2`), `fast stairs 16x9` (`0.082 s`, `mean=78`, `sha=dd03bcb2cc1d`), `fast stairs 64x36` (`0.285 s`, `mean=74`, `sha=596f4d49875d`), `save stairs 16x9 | claim` (`0.378 s`, `mean=78`, `sha=dd03bcb2cc1d`), `fast town 16x9` (`0.196 s`, `mean=66`, `sha=23a9d2d9fe67`), **`fast desk 16x9` (`80.452 s`, `mean=78`, `sha=085953fad435`)**, and **`fast desk 64x36` (`79.767 s`, `mean=72`, `sha=bc4444ab0945`)**.
    - **Unified 3-platform prebuilt release ([`v0.6.0-preview`](https://github.com/RattleNative/rattle/releases/tag/v0.6.0-preview))**: `x86_64-linux` static-pie (`110.3 MiB`), `x86_64-windows` (`40.9 MiB` + `antt_facade.dll`), and `aarch64-macos` (`89.9 MiB` + `libantt_facade.dylib`), with `SHA256SUMS.txt`.
  - **Phase 2 M11 (AArch64 `X0`–`X7` Write-Back GPR Cache, Immediate ALU/Shift Fast Paths, `room` Scene Pass, `v0.7.0-preview`)**:
    - Added an 8-slot caller-saved **`X0`–`X7` write-back GPR cache** in [`lower.rt`](rattle/compiler/backend/aarch64/baseline/src/lower.rt) (with dead-temp spill elision, zero-instruction `Rvalue::Operand` copy renaming, `Cond`/`Switch` read-before-flush, and `Return` no-spill clear), reserved callee-saved `X19`–`X26` for non-temp locals in [`abi.rt`](rattle/compiler/backend/aarch64/baseline/src/abi.rt), added immediate ALU/shift fast paths (`AddImm`, `SubImm`, `CmpImm`, `LslImm`, `LsrImm`, `AsrImm`), and eliminated redundant `fmov`s in `Rvalue::ChooseBits` and `UnaryOp::Canonical`.
    - Shrank `examples/ray_tracer` `demo-o3` further from 3.6 → 2.9 → **2.6 MiB** (`-27.8%` vs M9).
    - **Warm `zlib` (`faster` variant, 19 crates, 1 MiB level-6, exact `3,134 B` / `0.30%`, SHA-256 `7b24e833a5f25b7d`, Python interop OK)**: M8 dev `1.10 / 18.75 MiB/s` → M9 dev `2.10 / 41.95 MiB/s` → M10 dev `2.91 / 55.27 MiB/s` → **M11 dev `4.06 / 66.59 MiB/s`** (`+40%` / `+20%` vs M10); **`-O3` reaches `26.38 MiB/s` compress (`0.038 s`, `+51%` vs M10, `24.0×` vs M8, `1.74×` faster than Windows `-O3`) and `208.32 MiB/s` decompress (`0.005 s`, `+18%` vs M10, `12.2×` faster than Windows `-O3`)**.
    - **Self-hosted `examples/ray_tracer` (`demo-o3` 2.6 MiB, `claim-o3` 1.1 MiB, zero `codesign`) — 8/8 checks pass with 100% bit-identical output vs Windows x86-64**: `plain stairs 16x9` (`0.381 s`, `mean=78`, `sha=8380e05328a2`), `fast stairs 16x9` (`0.023 s`, `mean=78`, `sha=dd03bcb2cc1d`), `fast stairs 64x36` (`0.160 s`, `mean=74`, `sha=596f4d49875d`), `save stairs 16x9 | claim` (`0.351 s`, `mean=78`, `sha=dd03bcb2cc1d`), `fast town 16x9` (`0.194 s`, `mean=66`, `sha=23a9d2d9fe67`), **`fast desk 16x9` (`43.868 s`, `1.83×` vs M10, `mean=78`, `sha=085953fad435`)**, **`fast desk 64x36` (`42.826 s`, `1.86×` vs M10, `mean=72`, `sha=bc4444ab0945`)**, and newly passing **`fast room 16x9` (`45.541 s`, `mean=100`, `0/432` byte diff vs Windows x86-64, full PPM `sha=5b5a7f4dd405`)**.
    - **Unified 3-platform prebuilt release ([`v0.7.0-preview`](https://github.com/RattleNative/rattle/releases/tag/v0.7.0-preview))**: `x86_64-linux` static-pie (`110.4 MiB`), `x86_64-windows` (`41.0 MiB` + `antt_facade.dll`), and `aarch64-macos` (`90.0 MiB` + `libantt_facade.dylib`), with `SHA256SUMS.txt`.
  - **Phase 2 M12 (AArch64 Direct FP Load/Store, Optimal `mov_imm64`, Cold-Diverging `Cond`, Single-Def Copy Aliasing, `v0.8.0-preview`)**:
    - Added direct FP load/store instructions (`LdrF`/`StrF`) in [`inst.rt`](rattle/compiler/backend/aarch64/src/inst.rt) and [`encode.rt`](rattle/compiler/backend/aarch64/src/encode.rt), and upgraded `Assembler::mov_imm64` in [`assembler.rt`](rattle/compiler/backend/aarch64/src/assembler.rt) to emit optimal `MOVZ`/`MOVN` + `MOVK` (1 instruction for single-halfword FP constants).
    - Upgraded `UseScan` in [`abi.rt`](rattle/compiler/backend/aarch64/baseline/src/abi.rt) with exact flush-boundary region splitting (`rv_may_flush`, pre-read region splits for `Call`/`Bulk`/`Vector`/`ReadConstant`), `LocalSlot::immutable` tracking, and `body_is_empty`/`body_exits_to_depth`/`body_always_diverges` helpers.
    - Added direct FP stack/address load/store, zero-instruction single-def copy aliasing (`Operand`/`Canonical`/`ChooseBits`/bool `Ne`/`Eq`), cold-diverging `Cond` cache snapshot/restore, linear `WithStorage`/`WithWitness`/non-exit `Block`, shifted-register `compute_place_addr` (`ADD LSL`), direct-to-`dst` `Load`/`Extract`/`WithStorage`/`StaticPointer`, and `Switch` `CmpImm` in [`lower.rt`](rattle/compiler/backend/aarch64/baseline/src/lower.rt).
    - Shrank `rattle-mac` from 137.2 → 103.4 → 91.4 → 90.0 → **`85.9 MiB`** (**`-37.4%`**), `examples/ray_tracer` `demo-o3` from 3.6 → 2.9 → 2.6 → **`2.4 MiB`** (**`-33.3%` vs M9**), and `claim-o3` to **`1.0 MiB`**.
    - **Warm `zlib` (`faster` variant, 19 crates, 1 MiB level-6, exact `3,134 B` / `0.30%`, SHA-256 `7b24e833a5f25b7d`, Python interop OK)**: M8 dev `1.10 / 18.70 MiB/s` → M9 dev `2.10 / 42.46 MiB/s` → M10 dev `2.91 / 56.53 MiB/s` → M11 dev `4.05 / 66.19 MiB/s` → **M12 dev `4.45 / 70.23 MiB/s`**; **`-O3` compress jumps to `36.16 MiB/s` (`0.028 s`, `+36%` vs M11, `32.9×` vs M8, `2.38×` faster than Windows `-O3`), decompress `214.62 MiB/s` (`0.005 s`)**.
    - **Self-hosted `examples/ray_tracer` (`demo-o3` 2.4 MiB, `claim-o3` 1.0 MiB, zero `codesign`) — 8/8 checks pass with bit-identical output vs Windows x86-64**: `plain stairs 16x9` (`0.350 s`, `mean=78`, `sha=8380e05328a2`), `fast stairs 16x9` (`0.034 s`, `mean=78`, `sha=dd03bcb2cc1d`), `fast stairs 64x36` (`0.141 s`, `mean=74`, `sha=596f4d49875d`), `save stairs 16x9 | claim` (`0.357 s`, `mean=78`, `sha=dd03bcb2cc1d`), `fast town 16x9` (`0.122 s`, `1.59×` vs M11, `mean=66`, `sha=23a9d2d9fe67`), **`fast desk 16x9` (`38.440 s`, `2.09×` vs M10, `mean=78`, `sha=085953fad435`)**, **`fast desk 64x36` (`37.793 s`, `2.11×` vs M10, `mean=72`, `sha=bc4444ab0945`)**, and **`fast room 16x9` (`41.805 s`, `mean=100`, `sha=5b5a7f4dd405`, `body_sha=6d4b7ce3cd24`, `0/432` byte diff vs Windows x86-64)**.
    - **Unified 3-platform prebuilt release ([`v0.8.0-preview`](https://github.com/RattleNative/rattle/releases/tag/v0.8.0-preview))**: `x86_64-linux` static-pie (`110.4 MiB`), `x86_64-windows` (`41.0 MiB` + `antt_facade.dll`), and `aarch64-macos` (`85.9 MiB` + `libantt_facade.dylib`), with `SHA256SUMS.txt`.
  - **Phase 2 M13 (AArch64 Unlimited Constant/Copy Aliasing, `D3`–`D7`/`X8` Constant Caches, Zero-Cost `Float`/`MaybeNan` Casts, Full 9/9 `ray_tracer` incl. `hall`, `v0.9.0-preview`)**:
    - Added cold-branch zero weighting (`cold`, `hot_uses`) and `LocalSlot::unused` in [`abi.rt`](rattle/compiler/backend/aarch64/baseline/src/abi.rt) so cold panic branches never steal callee-saved `X19`–`X26`/`D8`–`D15` registers.
    - In [`lower.rt`](rattle/compiler/backend/aarch64/baseline/src/lower.rt): replaced the 16-entry alias array with an `O(1)` unlimited `LocalAlias` table supporting both immutable-copy and constant propagation (unlocking `LSL #imm`, `ADD #imm`, `CMP #imm`, and `Fdiv → Fmul` chains); added zero-cost same-size `Float`/`MaybeNan` and direct int-to-int `Rvalue::Cast` paths; added a 5-slot FP constant cache (`D3`–`D7`) and 1-slot multi-word GPR constant cache (`X8`); added exact IEEE-754 power-of-2 `Fdiv → Fmul` reciprocal lowering; and elided unused `WithStorage`/pure constant definitions.
    - Shrank `rattle-mac` to **`85.7 MiB`** (`-37.5%` vs initial `137.2 MiB`), `examples/ray_tracer` `demo-o3` from 3.6 → 2.9 → 2.6 → 2.4 → **`2.1 MiB`** (**`-41.7%` vs M9**), `compress-o3` to **`452 KiB`**, and `round_trip-o3` to **`501 KiB`**.
    - **Warm `zlib` (`faster` variant, 19 crates, 1 MiB level-6, exact `3,134 B` / `0.30%`, SHA-256 `7b24e833a5f25b7d`, Python interop OK)**: M8 dev `1.10 / 18.82 MiB/s` → M9 dev `2.10 / 40.77` → M10 dev `2.91 / 56.54` → M11 dev `4.03 / 66.08` → M12 dev `4.45 / 72.91` → **M13 dev `4.64 / 72.49 MiB/s`**; **`-O3` reaches `44.29 MiB/s` compress (`0.023 s`, `+21%` vs M12, `40.3×` vs M8, `2.92×` faster than Windows `-O3`) and `241.36 MiB/s` decompress (`0.004 s`, `14.1×` faster than Windows `-O3`)**.
    - **Self-hosted `examples/ray_tracer` (`demo-o3` 2.1 MiB, `claim-o3` 1.0 MiB, zero `codesign`) — ALL 9/9 checks pass with 100% bit-identical SHA-256 vs Windows x86-64**: `plain stairs 16x9` (`0.326 s`, `mean=78`, `sha=8380e05328a2`), `fast stairs 16x9` (`0.020 s`, `mean=78`, `sha=dd03bcb2cc1d`), `fast stairs 64x36` (`0.120 s`, `mean=74`, `sha=596f4d49875d`), `save stairs 16x9 | claim` (`0.353 s`, `mean=78`, `sha=dd03bcb2cc1d`), `fast town 16x9` (`0.109 s`, `mean=66`, `sha=23a9d2d9fe67`), **`fast desk 16x9` (`32.526 s`, `2.47×` vs M10, `mean=78`, `sha=085953fad435`)**, **`fast desk 64x36` (`32.053 s`, `2.49×` vs M10, `mean=72`, `sha=bc4444ab0945`)**, **`fast room 16x9` (`38.905 s`, `mean=100`, `sha=5b5a7f4dd405`, `body_sha=6d4b7ce3cd24`)**, and newly passing **`fast hall 16x9` (`86.022 s`, `mean=101`, `sha=01a7a78c10db`, `body_sha=d21989322433`)**.
    - **Unified 3-platform prebuilt release ([`v0.9.0-preview`](https://github.com/RattleNative/rattle/releases/tag/v0.9.0-preview))**: `x86_64-linux` static-pie (`110.5 MiB`), `x86_64-windows` (`41.0 MiB` + `antt_facade.dll`), and `aarch64-macos` (`85.7 MiB` + `libantt_facade.dylib`), with `SHA256SUMS.txt`.
  - **Phase 2 M14 (AArch64 `StpF`/`LdpF`, Out-of-Line Cold Blocks, Zero-Copy Indirect Params, Cross-Compile Sign-Extension Fix, Full 42-Lib AnTT `verdict`, `v0.10.0-preview`)**:
    - Added direct FP pair save/restore (`StpF`/`LdpF`) in [`inst.rt`](rattle/compiler/backend/aarch64/src/inst.rt) and [`encode.rt`](rattle/compiler/backend/aarch64/src/encode.rt); added `cold_only`, `body_has_with_storage`, `body_has_exit_ge`, `body_only_exits_at_end`, and `indirect_param_ptr` (`only_extracted`) analysis in [`abi.rt`](rattle/compiler/backend/aarch64/baseline/src/abi.rt).
    - In [`lower.rt`](rattle/compiler/backend/aarch64/baseline/src/lower.rt): added cold-only `StaticPointer` rematerialization, single-`MOVZ`/`MOVN`-aware `X8` constant caching, `shift12` ALU/compare immediates, 2- and 3-statement compare-branch fusion (`CMP`/`FCMP` + `B.cond`), out-of-line `cold_blocks` deferral, non-flushing scratch intrinsics, folded `FP - off` addressing in `Extract`/`Wide`, trailing-`Exit(0)` `Block` elision, trailing-`Return` fall-through, and zero-copy immutable `PassMode::Indirect` parameter pointers.
    - **Cross-compilation sign-extension fix**: aligned 490,861-line disassembly diff between Windows x86-64 cross-compiled and Apple Silicon native `demo-o3` caught 5 sites where `(bits as i16/i32) as i64 as u64` in `operand_in_gpr_exact_avoid` was zero-extended by the x86-64 host compiler (causing `fast town 16x9` overflow on `-4000i16`); replaced with explicit bitmask sign extension, achieving **0 opcode diffs across all 490,861 instructions** and byte-identical output between Windows x86-64 → macOS ARM64 cross-compile and native Apple Silicon builds (`round_trip-o3`, `plain stairs 16x9`, `fast stairs 16x9`, `fast town 16x9`, zero `codesign`).
    - Shrank `rattle-mac` to **`83.0 MiB`** (`87,045,208 B`, `-39.5%` vs initial `137.2 MiB`), `decompress-o3` to **`291 KiB`**, `compress-o3` to **`436 KiB`**, `round_trip-o3` to **`484 KiB`**, `demo-o3` to **`2,180,308 B` (`2.1 MiB`)**, and `claim-o3` to **`1,040,984 B` (`1.0 MiB`)**.
    - **Warm `zlib` (`faster` variant, 19 crates, 1 MiB level-6, exact `3,134 B` / `0.30%`, SHA-256 `7b24e833a5f25b7d`, Python interop OK)**: M14b dev **`5.28 / 85.14 MiB/s`** (`+9.8%` / `+9.8%` vs M13); **`-O3` reaches `46.66 MiB/s` compress (`0.021 s`, `3.07×` faster than Windows `-O3`) and `273.70 MiB/s` decompress (`0.004 s`, `16.0×` faster than Windows `-O3`)**.
    - **Self-hosted `examples/ray_tracer` (`demo-o3` 2.1 MiB, `claim-o3` 1.0 MiB, zero `codesign`) — ALL 9/9 checks pass with 100% bit-identical SHA-256 vs Windows x86-64**: `plain stairs 16x9` (`0.379 s`, `mean=78`, `sha=8380e05328a2`), `fast stairs 16x9` (`0.020 s`, `mean=78`, `sha=dd03bcb2cc1d`), `fast stairs 64x36` (`0.115 s`, `mean=74`, `sha=596f4d49875d`), `save stairs 16x9 | claim` (`0.323 s`, `mean=78`, `sha=dd03bcb2cc1d`), `fast town 16x9` (`0.103 s`, `mean=66`, `sha=23a9d2d9fe67`), **`fast desk 16x9` (`29.695 s`, `2.71×` vs M10, `mean=78`, `sha=085953fad435`)**, **`fast desk 64x36` (`30.357 s`, `2.63×` vs M10, `mean=72`, `sha=bc4444ab0945`)**, **`fast room 16x9` (`37.391 s`, `mean=100`, `sha=5b5a7f4dd405`, `body_sha=6d4b7ce3cd24`)**, and **`fast hall 16x9` (`80.638 s`, `mean=101`, `sha=01a7a78c10db`, `body_sha=d21989322433`)**.
    - **Native macOS 42-library AnTT multi-crate prover pipeline**: fresh `mylib` + `app` (`interface` → `contracts` → `theorem` → `typing` → `verdict --target aarch64-macos`) passed all 9 steps on Apple Silicon macOS (zero `codesign`), producing a `50,264 B` self-signed Mach-O exiting **`42`**.
    - **Unified 3-platform prebuilt release ([`v0.10.0-preview`](https://github.com/RattleNative/rattle/releases/tag/v0.10.0-preview))**: `x86_64-linux` static-pie (`110.5 MiB`), `x86_64-windows` (`41.1 MiB` + `antt_facade.dll`), and `aarch64-macos` (`83.0 MiB` + `libantt_facade.dylib`), with `SHA256SUMS.txt`.

### Reproducible Build Scripts

- **Windows x86-64**: [`scripts/build-windows.sh`](scripts/build-windows.sh) rebuilds runtime/link/adapter objects, relinks `win-dev/bootstrap` first (required before relinking `rattle.exe`), links `win-dev/rattle.exe` with `--target x86_64-windows --win-dll antt_facade.dll` (supporting both `--target x86_64-windows` and cross-compiling `--target aarch64-macos`), and stages the `antt_facade.dll` Cargo build archive from [`rattle/bootstrap/win-dll/`](rattle/bootstrap/win-dll/).
- **macOS ARM64**: [`scripts/build-macos-arm64.sh`](scripts/build-macos-arm64.sh) builds host `rattle-arm64` from [`rattle/compiler/backend/aarch64/`](rattle/compiler/backend/aarch64/), self-hosts `rattle-arm64-mac` (56 crates) and `bootstrap-arm64` (76 crates), links `rattle-mac` with `--dylib @loader_path/libantt_facade.dylib --shims <antt.shims>` (with unified `rattle build --unproved --target aarch64-macos`), and stages the `libantt_facade.dylib` Cargo build archive from [`rattle/bootstrap/mac-dylib/`](rattle/bootstrap/mac-dylib/).

---

Rattle is a Rust-like, dependently-typed language with the following goals:

- **Correctness**: Rattle enables end-to-end verification of general-purpose programs, all the way down to their executable's bytes running on the target processor. It includes memory safety by default but scales up to functional correctness proofs of large systems, and it clearly states its assumptions on its environment.
- **Fast compilation**: Rattle aims for 10x faster debug builds than Rust and fast incremental builds, with less than 100ms from an edit to a binary in incremental mode.
- **Fast binaries**: Rattle is as expressive as Rust and is suitable for low-level systems programming, from OS kernels and drivers to language runtimes to distributed systems. It has a fully verified, self-hosted O3 backend that is competitive with LLVM O3.

We built Rattle to enable the development of high-performance, general-purpose programs with strong correctness guarantees and a relatively small trusted codebase. Our design of Rattle is intended to scale to large codebases and with increasing model intelligence, where smarter models can assist with mechanizing the proofs for increasingly complex implementations. We believe formal verification of programs is a critical technology for enabling the correct and secure development of software when LLMs write most code.

This repository contains several major artifacts:

| Folder | Contents |
|---|---|
| [`rattle/`](rattle/README.md) | The Rattle language: its compiler, program logic, standard library and examples |
| [`antt/`](antt/README.md) | AnTT, the dependent type theory and proof assistant in which contracts and proofs are written |
| [`x86-model/`](x86-model/README.md) | A formal model of x86 processors and Linux processes, in both Lean and AnTT |

## Overview

Rattle functions are annotated with `requires` and `ensures` contracts, which are expressed in AnTT. For example, this accessor of [a `Vec`](rattle/tests/programs/vec/vec/src/lib.rt) has no bounds check, since each caller proves that the index is in bounds.

```rattle
#[total]
pub fn at(&self, index: usize) -> &T
    requires { index < length self.now }
    ensures { specs.IsAt self.now index result.now }
{
    unsafe { &*self.buffer.as_ptr().add(index) }
}
```

Rattle has fully defined formal semantics on its MIR, the compiler's intermediate representation, and a function's contracts are lifted into proof obligations over its MIR. The compiler then lowers MIR into an x86 Linux executable via its verified backends, and each backend has to prove that it preserves the original program's semantics. Because the surface language does not currently have defined semantics, the frontend's compilation of Rattle source to MIR is trusted. 

The compiler itself is [bootstrapped directly from AnTT](rattle/README.md#bootstrapping). See [the threat model](rattle/docs/THREAT_MODEL.md) for more details.

## Demos

### Rattle

- [A verified compiler](rattle/examples/exprc/README.md) from a small expression language to x86 executables. Its specification is just an interpreter, and its theorem is one line: when Linux loads and runs the bytes it emits, they print what the interpreter returns.
- [A verified zlib](rattle/examples/zlib/README.md) that decompresses whole files about 1.5x as fast as libdeflate, the fastest unverified library in our preliminary benchmark. Three implementations meet the same 500-line specification, and even the inline AVX-512 assembly is proved.
- [A verified ray tracer](rattle/examples/ray_tracer/README.md), proved from the physics over real numbers down to floating point, SIMD and threads. Its specification is proven to converge to the rendering equation, and the implementation is competitive with industry ray tracers on millions of shapes (preliminary).

### AnTT

- [Nearly all of Lean's Mathlib](antt/mathlib/README.md), as an AnTT library: over 230,000 theorems, translated and checked.
- [An existing Lean proof of the Generalized Riemann Hypothesis](antt/mathlib/README.md), based on Levent Alpöge's proof with Claude, and translated into 1.4 GB of AnTT proof terms and checked. The same checker that verifies your Rattle programs scales to research mathematics. Note that this proof has not been peer-reviewed yet.

### The formal x86 processor model

- [Linux boots on the model](x86-model/x86-examples/README.md), from reset to a shell on four processors. It can also boot a second Linux inside a virtual machine. The model is executable (in Lean) and complete enough to run a real kernel.
- [Full user-space applications](x86-model/x86-examples/README.md), such as GCC, Python, Java with its JIT, nginx and Doom run. Even Lean runs on the model, where it checks a proof about the model while running on the model.
- [A verified compiler for a small expression language in Lean](x86-model/x86-demo/README.md), the counterpart of the Rattle one, shows how to prove programs against the model.

## Getting Started

- To write Rattle programs, [build the compiler](rattle/README.md#building-from-source) and read [the guide](rattle/docs/GUIDE.md).
- To learn AnTT, read [the primer](antt/docs/primer.md).
- To work with an AI model, give it [the two skills](skills). They follow the Agent Skills format, so you can copy them into your tool's folder of skills.
- To run binaries on the x86 processor model, follow [its build instructions](x86-model/README.md#building) and look at [the demo applications](x86-model/x86-examples/README.md).

## Security considerations

[The threat model](rattle/docs/THREAT_MODEL.md) enumerates the trusted base, and lists known holes. [AnTT's README](antt/README.md#trusted-base) describes the proof checker's trusted base.

- AnTT and Rattle both have known holes, and there may be more. Please do not use either for production use cases.
- Bootstrapping the Rattle toolchain depends on AnTT, which is currently unverified, which then uses the Rust toolchain. Theorems about Rattle's compiler do not strictly carry over to the `rattle` executable since it statically links AnTT and musl.
- Our proofs end at a model of x86 and Linux, whose match with the real ones is tested, not proved. It makes assumptions about its environment, and nothing checks them at run time. For example, it assumes the processor and kernel have no bugs, no debugger is attached, and nobody (including the program itself) writes to its memory through `/proc`. See [the threat model summary](rattle/docs/THREAT_MODEL.md#the-machine) and the full lists of assumptions for [Linux](x86-model/x86-user/docs/CLAIM.md) and [the processor](x86-model/x86/docs/CLAIM.md).
- A check does not defend against hostile build files or forged caches. Do not share AnTT's or Bazel's cache with people or jobs that you do not trust.
- Rattle makes no guarantees for a program that's built without proofs.
- The scripts under `tools` and `tests` folders are for trusted input only.

## Open questions

- **Effects**: Contracts can say which system calls a function makes and whether it may panic or fail to terminate, but each statement has its own mechanism. Can we unify these with an effect system in the surface language?
- **Contract legibility**: How can we make contracts legible to human readers that aren't familiar with AnTT? And how can we design the "pit of success" for adopting formal methods?
- **Proving abort-freedom with stack and heap overflows**: Rattle's semantics model stack and heap overflows but currently don't provide a mechanism to rule them out. How should resource bounds look in contracts and get passed to the optimizing backend?
- **Proving liveness and constant time**: We can prove termination but can't show liveness or security properties around timing or side channels.
- **Proving FFI**: Calls to C take their declared contract as an axiom, and no theorem covers the resulting executable. Is there a way we can easily compose theorems across languages?
- **Rattle for kernel development**: Rattle is ideal for high assurance kernel development but needs a freestanding target, model of the hardware, and assembly stubs that don't conform to the calling convention.
- **More targets**: How should library crates be proven across multiple target architectures and operating systems? We currently only support x86-64 Linux with no glibc.
- **Scaling verification**: Rattle currently verifies a single userspace Linux process. How can it scale up to theorems for large distributed systems?
- **Incremental adoption**: How can we make it easy to incrementally adopt Rattle within an existing Rust crate graph as well as from other language ecosystems, like JavaScript, the JVM, and .NET?
- **Toolchain and package management**: Rattle currently assumes a monorepo-like setup driven by Bazel and doesn't provide any package registry.

## Acknowledgments

Rattle builds on decades of work from the programming languages community. We owe the most to:

- **Rust**: Rattle's syntax, type system, MIR, and standard library all follow Rust's, and our borrow checker follows Polonius. Our design for pinning comes from withoutboats's articles, especially Pinned Places (withoutboats, 2024).
- **RustBelt and its successors**: Our program logic builds on Iris (Jung et al., JFP 2018), RustBelt (Jung et al., POPL 2018), RustBelt Meets Relaxed Memory (Dang et al., POPL 2020), RustHornBelt (Matsushita et al., PLDI 2022), RefinedRust (Gäher et al., PLDI 2024) and its follow-up (Gäher et al., OOPSLA 2026), and Nola (Matsushita et al., PLDI 2025).
- **Semantics**: MIR's semantics draw on MiniRust, Miri (Jung et al., POPL 2026), Interaction Trees (Xia et al., POPL 2020), Choice Trees (Chappe et al., POPL 2023), and VIP (Lepigre et al., POPL 2022).
- **Termination and deadlock freedom**: We follow Deadlock-Free Channels and Locks (Leino et al., ESOP 2010), Modular Termination Verification (Jacobs et al., ECOOP 2015), and Ghost Signals (Reinhard et al., CAV 2021).
- **Verified compilation**: Our backend's proofs follow the papers on CompCert (Leroy, CACM 2009) and Concurrent CompCert (Cuellar et al., Princeton TR 2020), along with Sequential Reasoning for Optimizing Compilers under Weak Memory Concurrency (Cho et al., PLDI 2022).
- **Compilers and runtimes**: We take our approach to generics from Swift, many optimizations from LLVM, our compiler's data-oriented design from Zig, and our allocator's design from Mimalloc (Leijen et al., APLAS 2019).
- **Type theory**: AnTT implements Cartesian cubical type theory (Angiuli et al., MSCS 2021) with higher inductive types (Cavallo et al., POPL 2019). It draws on cooltt, redtt, Agda, and András Kovács's cctt and smalltt, and its libraries follow Lean and Mathlib.
- **Processor and memory modeling**: We implement a standard non-deterministic operational semantics that describe x86 processors. The instruction semantics are based on the Intel and AMD manuals, as well as on synthesis of observed experimental data, similar to Stratified Synthesis (Heule et al., PLDI 2016). We implement an x86-TSO memory model (Sewell et al., CACM 2010).

See [Rattle's related work](rattle/RELATED_WORK.md), [AnTT's sources](antt/docs/sources.md), and [the notices](NOTICE) for the full lists.

## License

Copyright 2026 Anthropic PBC

The code is under the [Apache License 2.0](LICENSE), except where a folder's `NOTICE` or license file says otherwise. [`NOTICE`](NOTICE) lists the notices for the work of others.
