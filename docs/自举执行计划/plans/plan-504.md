# Plan 504 (`ST-1`): Pure RX/ZX SIMD `std:utf` & `std:encoding/codec`

- **Target Todo**: `ST-1` in [docs/todos_self_hosted.md](../../todos_self_hosted.md)
- **Design Reference**: [docs/zx_simd_toolchain_plan.md](../../zx_simd_toolchain_plan.md) & [skills/simd-toolchain-benchmark/SKILL.md](../../../skills/simd-toolchain-benchmark/SKILL.md)
- **Acceptance Bar**: Every `ST-1` pure RX/ZX benchmark `>= 94%` (`<= 6%` tolerance) of same-machine pure Zig `zsimd` in isolated runs (`--optimize fast --cpu native`), plus all tests, `w504-stage1 <= 13.00 MB`, `STAGE1_SMOKE=PASS`, `x86_64_v3` cross-compile, and repo/lint checks.

## Track A (`--owns packages/std/src/simd.zig --owns packages/std/interfaces/simd.d.zx --owns packages/std/src/encoding.zig --owns packages/std/src/bytes/fast.zig --owns packages/core/src/utf8.zig`)

- [x] Extend `packages/std/interfaces/simd.d.zx` & `packages/std/src/simd.zig` with `Vec16x3`, `Vec16x4`, `Vec24`, `loadVec8U16`, `loadVec4U32`, `signedLteq16`, `widenU8ToU16Vec16`, `widenU8ToU32Vec16`, `truncateU16ToU8Vec8`, `truncateU32ToU8Vec4`, `zipLo16`, `zipHi16`, `unzipEven16`, `unzipOdd16`, `tableLookup64` (ARM64 NEON `tbl` 4-reg), `tableLookup128`, `loadDeinterleave3` (`ld3`), `loadDeinterleave4` (`ld4`), `interleave3`, `interleave4`, `interleave3Low8` + `*Raw` helpers + x86_64/`-fno-llvm` scalar fallbacks.
- [x] Upgrade `packages/core/src/utf8.zig` with 64B ASCII fast path + 64B lookup4 SIMD UTF-8 validation (eliminating non-ASCII scalar fallback).
- [x] Upgrade `packages/std/src/bytes/fast.zig` `isValidUtf8` with 64B lookup4 SIMD UTF-8 validation.
- [x] Upgrade `packages/std/src/encoding.zig` Base64 & Hex encode/decode to SIMD while keeping 100% error & OOM parity (`InvalidPadding`, `InvalidCharacter`, `InvalidHex`) and `trustValidatedUtf8Slice` / `sliceBytes` intact.

## Track B (`--owns packages/std/src/utf`)

- [x] Implement pure RX/ZX SIMD `std:utf` module (`index.zx`, `model.zx`, `bom_length.zx`, `detect_bom.zx`, `validate_ascii.zx`, `check_utf8.zx`, `validate_utf8.zx`, `count_utf8.zx`, `count_utf16.zx`, `read_point.zx`, `append_point.zx`, `utf8_to_utf16.zx`, `utf16_to_utf8.zx`, `utf16_to_string.zx`, `utf8_to_utf32.zx`, `utf32_to_utf8.zx`, `utf32_to_string.zx`, `decode.zx`).

## Track C (`--owns packages/std/src/encoding`)

- [x] Implement pure RX/ZX SIMD `std:encoding/codec` module (`index.zx`, `base64_encode_len.zx`, `base64_decode_max_len.zx`, `base64_tables.zx`, `scalar_table.zx`, `base64_encode.zx`, `base64_decode.zx`, `encode_base64.zx`, `encode_base64_url.zx`, `decode_base64.zx`, `decode_base64_url.zx`, `hex_encode.zx`, `encode_hex.zx`, `encode_hex_upper.zx`, `hex_decode.zx`).

## Registration & Targeted Pilot Verification

- [x] Register `"std:utf"` and `"std:encoding/codec"` (`"kind": "source"`) in `packages/std/modules.json`.
- [x] Run `allocation_test.zig`, `bytes_test.zig`, `w504-stage1` build (`12.37 MB`), and `packages/cli` build.

## Track D (`test-standard-utf` + `zray_bench` + `run_bench.py`)

- [x] Track D1 (`packages/test/tests/standard/utf`, `packages/test/build/standard_utf.zig`, `packages/test/build.zig`): unit/edge-case/E2E RX app tests + `simdutf_oracle.txt` parity.
- [x] Track D2 (`skills/simd-toolchain-benchmark/zray_bench`, `skills/simd-toolchain-benchmark/scripts/run_bench.py`): 14 `ST-1` benchmarks, `--zray-bin`, `--only-group`, `--bench-only`, `--pause`, and `>= 94%` relative check.

## Tuning & Final Acceptance

- [x] Inspect ARM64 NEON disassembly (`ld3.16b`, `ld3.8b`, `ld4.16b`, `tbl.16b`, `zip1`/`zip2`, `uzp1`/`uzp2`, `umaxv.16b`) and iterate until all 14 `ST-1` benchmarks achieve `>= 94%` of same-machine `zsimd` (`96.51% - 208.02%`, 14/14 PASS).
- [x] Run final acceptance once (`w504-stage1 12.39 MB <= 13.00 MB`, `STAGE1_SMOKE=PASS wall=11.81s max_rss=318MB`, `test-standard-utf`, `test-standard-json`, `packages/compiler` unit tests, `x86_64_v3` cross-compile, `format:zray:check`, `zxc lint`, `test:rules` 53/53, `check_repo_rules.py`, `audit_wave.py --diagnosis-gate`, `git diff --check`; `allocation_test.zig` & `bytes_test.zig` verified on native SIMD edits).
- [x] Update docs (`todos_self_hosted.md`, `plan-504.md`, `wave-504.md`, `HANDOFF.md`), commit, and push to `origin/master`.
