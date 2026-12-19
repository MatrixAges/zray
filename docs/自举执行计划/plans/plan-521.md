# ST-10b Plan (`plan-521.md`): Pure RX/ZX `std:compress` (`libdeflate`-class SIMD DEFLATE / Zlib / Gzip)

## Scope

Implement pure ZX `std:compress` (`packages/std/src/compress/**`, registered in `packages/std/modules.json`, keeping legacy `std:zlib` untouched) matching the standalone pure-Zig `zsimd.deflate` engine, plus RX framing/compression pipelines and E2E app tests in `packages/test/tests/standard/compress/**`, achieving `ALL_PARITY_PASS=true` (`MIN_PARITY_RATIO >= 0.9400`) in isolated benchmarks.

## Tracks & Checklist

- [x] **Track A1 (`std:simd` + `modules.json` + `compress/{const,model,tables.const,checksum/*,framing/*}`)**:
    - Owns: `packages/std/interfaces/simd.d.zx`, `packages/std/src/simd.zig`, `packages/std/modules.json`, `packages/std/src/compress/const.zx`, `packages/std/src/compress/model.zx`, `packages/std/src/compress/tables.const.zx`, `packages/std/src/compress/checksum/**`, `packages/std/src/compress/framing/**`
    - Add pure-value SIMD/LE helpers (`widenU16ToU32Vec16`, `u32ToBytesLe`, `u64ToBytesLe`, `loadVec8`, `loadVec2U64FromBytes`, `hasHardwareClmul`, `hasHardwareCrc32`, `clmulLoLo`, `clmulHiHi`, `crc32Hw`), register `std:compress`, implement zero-shuffle 32B-column Adler-32 + PMULL/PCLMULQDQ+ARM CRC-32 + RFC 1950/1952 Zlib/Gzip framing & `compressBound`.
- [x] **Track A2 (`packages/std/src/compress/inflate/**`)**:
    - Owns: `packages/std/src/compress/inflate/**`
    - Implement 2-level packed-`u32` Huffman table builder + precomputed fixed tables, 64-bit LSB branchless bitreader, unrolled 2-literal fastloop + 16B SIMD/RLE match copy, slow safe tail, multi-member Gzip & Raw/Zlib/Gzip decompressors.
- [x] **Track A3 (`packages/std/src/compress/deflate/**` + `packages/std/src/compress/index.zx`)**:
    - Owns: `packages/std/src/compress/deflate/**`, `packages/std/src/compress/index.zx`
    - Implement levels `0..12` (`-1` -> `6`) dual-hash (`hash4` chain + `hash3` single-probe), SWAR `matchLength`, length-limited canonical Huffman encoder + RLE precode + exact Dynamic/Static/Stored block cost selection, 64-bit BitWriter, single-allocation Raw/Zlib/Gzip compressors, and public barrel `compress/index.zx`.
- [x] **Track B1 (Test/Bench Build Wiring + Fixtures + E2E App)**:
    - Owns: `packages/test/build/standard_compress.zig`, `packages/test/build.zig`, `packages/test/tests/standard/compress/compile.zig`, `packages/test/tests/standard/compress/fixtures/**`, `packages/test/tests/standard/compress/app_e2e/**`
- [x] **Track B2 (Execution Tests, RX Pipeline Tests & Isolated Benchmark)**:
    - Owns: `packages/test/tests/standard/compress/execution_test.zig`, `packages/test/tests/standard/compress/rx_execution_test.zig`, `packages/test/tests/standard/compress/bench.zig`
- [x] **Serial Verification, Optimization & Parity**:
    - `zxc format` + `zxc lint --semantic --check-ownership`, `packages/cli` rebuild (`ReleaseSafe`), `packages/compiler` `zig build test` (`ReleaseSafe`), `test-simd-vectors`, `test-standard-compress`, `x86_64-linux-gnu` (`baseline` & `x86_64_v3+pclmul`) cross-compile sanity, `bootstrap-stage` (`ReleaseSmall`, `bin=12.67MB`) + isolated `smoke_stage1.py` (`wall=11.57s`, `max_rss=411MB`, `STAGE1_SMOKE=PASS`), `bench-st10-compress` isolated run -> `MIN_PARITY_RATIO=0.9535` (`ALL_PARITY_PASS=true`, 18/18 workloads).
- [x] **Full Scoped Verification, Docs & Commit**:
    - `format.mjs --check`, `format:zray:check`, `test:rules` (55/55 OK), `check_repo_rules.py --files --check-serve` (`REPO_RULES=PASS`), `audit_wave.py --base HEAD --diagnosis-gate --check-serve` (`AUDIT=PASS`), tick `[x] ST-10` & sync `[x] CT-1..3` in `docs/todos_self_hosted.md`, write `wave-521.md`, update `HANDOFF.md`, commit & push cleanly.
