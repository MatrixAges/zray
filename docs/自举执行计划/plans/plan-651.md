# Plan 651: Close `DX-77` & Root-Cause Fixes for Remaining `BT-22` / `BT-23` / `BT-25` Outliers (`AR-31` Pure Compiler + Stdlib Wave)

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=on`, `CODEX_SPEED_TIER=fast` (`gpt-6.3-astra` `high` + `fast`), `AR-31` strict separation (ZERO edits under `skills/blood-as-teacher/` in this commit).
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w650-stage3/bin/zxc-bootstrap` (`14,851,712 B` / `14.16 MiB`, `SHA-256 09c47d01bb5eee64874b15033c9a4851cefdf5998cdc024bb3146703e8ac439d`)
> **Approved Cohesive Host Files**: `packages/std/src/sys/crypto_blake3_core.zig`

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track 1 (`dx77-encoding-float`)

**`--owns`**: `packages/std/src/encoding_std/`, `packages/std/src/encoding/`, `packages/std/src/utf/`, `packages/std/src/float_std/`, `packages/std/src/float/`, `packages/std/modules.json`

- [x] Upgrade `packages/std/src/encoding_std/decode_hex.zx` to zero-`tbl` pure-ALU SIMD (64B -> 32B bulk loop + 32B tail + scalar tail), accumulating validation across bulk loops and preserving exact error behavior (`InvalidHex` / `InvalidCharacter`).
- [x] Converge `std:encoding/codec` (`packages/std/src/encoding/`) onto `std:encoding` (`packages/std/src/encoding_std/`) as single source of truth (`DX-77`), deleting duplicate `encoding/{hex_decode,hex_encode,base64_decode,base64_encode,base64_tables,scalar_table}.zx`; unify the duplicated UTF-8 validator onto the fast 64B SIMD `check_utf8.zx` inside `encoding_std/` (`internal_exports` `isValidUtf8`) with `utf/validate_utf8.zx` delegating cleanly to `"std:encoding"` (no cyclic import since `utf` already imports `"std:encoding"`), while preserving all public exports of `std:encoding`, `std:encoding/codec`, and `std:utf`.
- [x] Deduplicate `power_of_five_128` in `packages/std/src/float/tables.const.zx` onto `std:float` (`float_std/tables.const.zx` via `"internal_exports": ["power_of_five_128"]`, preserving `dbox32_cache` and `decimal_powers` in `float/tables.const.zx`) and deduplicate `mulWide64` in `float_std/eisel_lemire.zx` onto `std:integer` (`DX-77`), keeping all public exports intact.

### Track 2 (`genz-simd-reduction`)

**`--owns`**: `packages/genz/src/analysis/iteration/`, `packages/test/tests/bounds/`

- [x] Add structured `genz` SIMD slice-reduction pre-loop lowering under `packages/genz/src/analysis/iteration/reduction/` for strictly proven pure contiguous slice wrapping-sum loops (`u8[]/u16[]/u32[]/u64[] -> u64`, `i32[]/i64[] -> i64`, `s.sum = s.sum +% elem`) guarded by `comptime @import("builtin").zig_backend == .stage2_llvm`, falling through cleanly to the scalar tail loop.
- [x] Add positive and negative soundness tests in `packages/test/tests/bounds/bounds_elimination_test.zig` and `packages/test/tests/bounds/bounds_soundness_test.zig` verifying `@Vector` + `@reduce(.Add` emission, bit-exact parity across boundary lengths, and non-emission for trapping `+`, non-unit stride, conditionals, or non-additive ops.

### Track 3 (`integer-parse-u64`)

**`--owns`**: `packages/std/src/integer/parse_decimal_u64.zx`

- [x] Reorder `parseDecimalU64` to put the `8..20`-digit SWAR hot path first with `.rodata` `pow10_8` / `tail_mask_u64` / `tail_mask_u32` tables, single combined branchless SWAR validation, and zero `IndexOutOfBounds` checks (splitting `1..3`-digit indexing to constant `0, 1, 2`).

### Track 4 (`blake3-neon-fast`)

**`--owns`**: `packages/std/src/sys/crypto_blake3_core.zig`

- [x] Overlap message add `(s[a] +% x) +% s[b]` in `mix`, mark batch chunk compression `noinline` to eliminate 175 NEON stack spills, optimize AArch64 NEON batch throughput (upgraded to 8 lanes on NEON + generalized `mergeParent`/`subtree` transposed parent-stack `gstack` merging, `rot8` `rotr`) while preserving 100% parity and `!llvm`/endian fallbacks (`16 MiB` `best=4.289ms`).

### Track 5 (`compress-inflate-deflate-crc32`)

**`--owns`**: `packages/std/src/compress/`

- [x] Upgrade `packages/std/src/compress/checksum/crc32_update.zx` to 16-way (256 B/iter) PMULL folding + parallel 16->8->4->2->1 tree halving before the 64B/16B/tail paths.
- [x] Implement reusable 12-bit fused double-symbol/short-match `totals`/`steps` inflate fast path (`fused_table.zx`, `fused_fill.zx`, `block_fast_fused.zx`) for `btype == 2` blocks with `src.length - in_pos >= 64` and clean fallback to `block_tail.zx`, bumping `raw_step.zx` slack to 640 B and keeping every file `<= 360` lines.
- [x] Eliminate `[0,0,0,0]` collision chain bottleneck in `packages/std/src/compress/deflate/` via direct 1-slot 6-byte `head_long` table, skip redundant `head3` updates when len >= 4 / `head_long` finds `len >= 12`, bound `insertSpan` to first 2 + last 3 positions for `len > 6`, inline fast XOR match extension, tune L6 config (`max_chain: 8, nice_len: 32, max_lazy: 8, max_insert: 32`), and flush 4/8 bytes per write in `emit_sequences.zx`.

### Track 6 (`csv-json-stream`)

**`--owns`**: `packages/std/src/csv/`, `packages/std/src/json/stream/`

- [x] Split `packages/std/src/csv/next_field.zx` into a compact unquoted/non-CR fast path + out-of-line `nextFieldSlow`, eliminate whole-struct `loop(scanner, ...)` copy in `refillNext`, and add quote-free/CR-free fast path in `refill.zx`.
- [x] Add 8-byte GPR SWAR short-string/key fast path in `packages/std/src/json/stream/{read_string,next_field}.zx` (with bounds-free 16B NEON fallback `& 15`), and optimize `read_uint64.zx` single-check digit parsing + inline whitespace + `,`/`}`-first terminators.

## Orchestrator Closeout Checklist

- [x] Wait for all 6 workers, kill finished `codex-worker` subagents, verify zero edits under `skills/blood-as-teacher/` and `git diff --check`
- [x] Standalone verification & micro-benchmark of Track 4 (`zig test -OReleaseFast packages/std/src/sys/crypto_blake3_core.zig` + 16 MiB timing check `4.289 ms`)
- [x] Incremental/targeted package tests (`packages/compiler`, `test-bounds-proof`, `test-standard-{utf,float,compress,json}`)
- [x] Monolithic ReleaseSmall 3-stage bit-exact `w651-stage1..3` (`stage2 == stage3`)
- [x] Rebuild root `./zig-out/bin/zxc` with `w651-stage3` & run full serial test suites (standard suites 1-by-1 under `--max-rss-mb 12288`)
- [x] Run 3x completely idle `smoke_stage1.py --bin "$S3"`, update `.cleanup-keep`, clean temp builds
- [x] Run `audit_wave.py --wave-gate --check-serve --unreferenced-bin "$S3"`, `check_repo_rules.py`, `test_repo_rules.py`, mark `[x] DX-77`, update docs, commit (`feat(...)`) & push
- [ ] Post-push isolated idle benchmarks (`BT-22`, `BT-23`, `BT-25` + `f64_parse_and_fmt`, `hex_encode`)
