# Plan 647: Pure-Leaf SIMD Auto-Inline, `try`-Capture Scratch Reclamation, Hardware Crypto & Zero-Alloc Streaming `std:csv` / `std:json` / `std:compress`

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=on`, `CODEX_SPEED_TIER=fast` (`gpt-6.3-astra` `high` + `fast`), `AR-31` strict separation (compiler/stdlib/tests ONLY — zero edits to `skills/blood-as-teacher/` in this commit).
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w645-stage3/bin/zxc-bootstrap` (`14,884,608 B` / `14.20 MiB`, `SHA-256 622f0f998d7311c5e928d20351292e104f6910c1b5434d35bf9dbb3074371cc2`)
> **Approved Cohesive Host Files**: `packages/std/src/simd_core.zig`, `packages/std/src/sys/crypto_blake3_core.zig`

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track 1 (`plan647-track1`)

**`--owns`**: `packages/genz/src/analysis/entry`, `packages/genz/src/analysis/uniqueness/order/callee_allocates.zx`, `packages/std/src/integer`, `packages/test/tests/midend`

- [x] Raise `maximum_routing_fields` to `5` in `packages/genz/src/analysis/entry/const.zx`
- [x] Support `Kind.Vector` fields in `packages/genz/src/analysis/entry/record_result.zx` and extend `inlined.zx` for pure SIMD/leaf helpers (`has_vector`, `!has_alloc` with `Kind.Vector` literal exemption)
- [x] Fix `try`-capture (`ExpressionKind.Capture`) allocation propagation in `packages/genz/src/analysis/uniqueness/order/callee_allocates.zx`
- [x] Add zero-alloc SWAR `parseDecimalU64(in: string): u64?` in `packages/std/src/integer/parse_decimal_u64.zx` and export in `packages/std/src/integer/index.zx`
- [x] Add end-to-end Zig/execution/edge-case tests in `packages/test/tests/midend/`

### Track 2 (`plan647-track2`)

**`--owns`**: `packages/std/interfaces/simd.d.zx`, `packages/std/src/simd_core.zig`, `packages/std/src/simd_with_abi.zig`, `packages/std/src/simd.zig`, `packages/std/src/crypto/hash`, `packages/std/src/sys/crypto_blake3_core.zig`, `packages/std/src/sys/crypto_blake3.zig`, `packages/std/src/sys/crypto.zig`, `packages/test/tests/expressions/simd_vectors_test.zig`, `packages/test/tests/standard/encoding_crypto`

- [x] Add `hasHardwareSha256` and `sha256BlocksHw` in `simd.d.zx` / `simd_core.zig` / `simd_with_abi.zig` / `simd.zig` (ARMv8 SHA-256 & x86 SHA-NI, portable fallback, standalone `simd_core.zig`)
- [x] Wire `sha256BlocksHw` bulk fast path into `packages/std/src/crypto/hash/sha256_update.zx`
- [x] Add 4-lane NEON / 8-lane AVX2 `SimdBlake3` into `packages/std/src/sys/crypto_blake3_core.zig`, re-export in `crypto_blake3.zig`, and wire into `packages/std/src/sys/crypto.zig` (`blake3`, `blake3File`) preserving exact snapshot compatibility
- [x] Add SHA-256 & BLAKE3 hardware/SIMD parity tests in `simd_vectors_test.zig` and `crypto_blake3_core.zig`

### Track 3 (`plan647-track3`)

**`--owns`**: `packages/std/src/csv`, `packages/std/src/json/stream`, `packages/std/src/json/index.zx`, `packages/test/tests/standard/csv`, `packages/test/tests/standard/json`

- [x] Add zero-alloc 64B SIMD streaming `CsvScanner` (`Quoting`, `CsvFieldStep`, `initScanner`, `nextField`, `unescapeField`) in `packages/std/src/csv/` with full RFC 4180 semantics & parity
- [x] Add zero-alloc direct byte-stream `std:json` scanner under `packages/std/src/json/stream/` and export via `packages/std/src/json/index.zx` (`streamInit`, `streamSkipWs`, `streamEnterObject`, `streamNextField`, `streamReadUint64`, `streamReadInt64`, `streamReadString`, `streamReadBool`, `streamReadNull`, `streamSkipValue`)
- [x] Add unit & `CountingAllocator` zero-alloc tests in `packages/test/tests/standard/csv/` and `packages/test/tests/standard/json/`

### Track 4 (`plan647-track4`)

**`--owns`**: `packages/std/src/compress`, `packages/test/tests/standard/compress`

- [x] Pass clamped RFC 1952 `ISIZE` hint from `inflate/gzip.zx` to `inflate/raw_step.zx` and honor `in.size_hint > 0` directly
- [x] Optimize `inflate/block_fast.zx`: entry length guard eliminating `[& 1023]`/`[& 255]` checks, refill threshold `< 48`, single-shot `len <= 16` match fast paths, and fast prefix/16B match copy for `2 <= dist < 16`
- [x] Optimize `deflate` match chain (`find_best_match.zx`, `insert_hash.zx`, `insert_span.zx`, `match_length.zx`, `level1.zx`, `level_chain.zx`) with in-place `mut` probe/insert + entry length guards + SWAR `match_length`
- [x] Add `ISIZE` / adversarial `ISIZE` / `dist = 1..15` / deflate round-trip tests in `packages/test/tests/standard/compress/execution_test.zig`

## Remediation (Pre-Closeout)

- [x] Raise Zig Sema eval branch quota (`@setEvalBranchQuota(100_000)`) in `packages/std/src/simd_core.zig:shufflePrev16` and `packages/genz/src/analysis/vector_runtime/lanes.zx` (adding `SetEvalBranchQuota` builtin token/printer support) so nested SIMD `inline fn` chains compile under LLVM, cross-target `x86_64-v3`, and `-fno-llvm`.
- [x] Resolve `DX-74`: extract shared `expressionAllocates` in `packages/genz/src/analysis/uniqueness/order/expression_allocates.zx`, reuse in `callee_allocates.zx` and `entry/inlined.zx`, pass `callee_allocates` to all function-level `entry/analyze` call sites (incl. `function_analysis.zig`), reject allocating `Call` targets in `inlined.zx`, and add regression tests for `Copy`, `Array.withCapacity`, `Array.filled`, and allocating helper calls.
- [x] Fix `streamSkipValue` scalar `pos` tracking in `packages/std/src/json/stream/skip_value.zx`, remove self-aliasing slice in `inflate/block_fast.zx`, restore ownership-clean table rebasing in `deflate/match/`, file `DX-75`, and rebuild `w647-stage1..3` + `./zig-out/bin/zxc` with updated `standard_source_catalog`.

## Orchestrator Closeout Checklist

- [x] Collect workers, kill subagents, check `git status --short` & `git diff --stat`, run per-file `zig ast-check`, `./zig-out/bin/zxc format --check`, `./zig-out/bin/zxc lint`, `git diff --check`
- [x] Run monolithic ReleaseSmall 3-stage bit-exact `w647-stage3` (`stage2 == stage3`) + check binary size (`14.15 MiB`) & `smoke_stage1.py` idle 3x (`9.97–10.09s / 251–253 MB`)
- [x] Rebuild `packages/cli`, `packages/pkgs`, root `./zig-out/bin/zxc` (remove `packages/cli/zig-out`), run split test batches + Zig codegen verification (`utf8_validate_16mb`, `hex_decode`, `gzip_bench`)
- [x] Run `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin ...`, `check_repo_rules.py`, `test_repo_rules.py`
- [x] Pin `w647-stage3`, clean stale artifacts, finalize `plan-647.md`, `wave-647.md`, `HANDOFF.md`, commit all changes with `feat(...)`, and push to `origin/master`
