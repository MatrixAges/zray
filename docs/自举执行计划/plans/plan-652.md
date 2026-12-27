# Plan 652: Close Remaining `BT-22` / `BT-23` / `BT-25` Outliers (`AR-31` Pure Compiler + Stdlib Wave)

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=on`, `CODEX_SPEED_TIER=fast` (`gpt-6.3-astra` `high` + `fast`), `AR-31` strict separation (ZERO edits under `skills/blood-as-teacher/`).
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w651-stage3/bin/zxc-bootstrap` (`14,884,560 B` / `14.19 MiB`, `SHA-256 33ad68758d1bf4c0ba116f92a7b9eb04b32e3b848835ea106debf078816584df`)
> **Approved Cohesive Host File**: `packages/std/src/sys/crypto_blake3_core.zig`

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track 1 (`genz-arena-large-cache`)

**`--owns`**: `packages/genz/src/analysis/arena_runtime/`

- [x] Raise `large_cache_classes` (`7 -> 8`) and `large_cache_max_bytes` (`4194304 -> 8388608`) in `const.zx` while keeping `large_cache_limit_bytes = 8388608` (8 MiB cap) so warm arenas reuse `4 MiB + 64 B` allocations (`hex_encode` `2 MiB -> 4 MiB` buffer) without relaxing the global 8 MiB retention cap or breaking `bt17` eviction tests.
- [x] Audit every caller under `packages/genz/src/analysis/arena_runtime/` (`clear_large_cache.zx` `sym.seven` bound, `prepare.zx`, `large_class.zx`, `large_alloc.zx`, `slab_cache.zx`) so all 8 classes use consistent constants/symbols and release cleanly on `deinit()`.

### Track 2 (`std-hex-encode-64b`)

**`--owns`**: `packages/std/src/encoding_std/hex_encode_raw.zx`

- [x] Unroll the SIMD bulk loop in `hex_encode_raw.zx` to 64 bytes/iteration (`4 × 16B -> 128B` output using `loadVec16`/`tableLookup16`/`zipLo16`/`zipHi16`/`appendSliceAssumeCapacity`) ahead of the existing 16B tail loop and scalar tail loop while preserving `Overflow` guards and `<= 360` lines.

### Track 3 (`std-blake3-neon-4ms`)

**`--owns`**: `packages/std/src/sys/crypto_blake3_core.zig`

- [x] Raise `max_level` to `12` (single `subtree` merge for 16 MiB), specialize comptime block flags (`start` on `block == 0`, `0` on `1..14`, `end` on `15`) in `batch`, and reduce AArch64 NEON register pressure / rotate cost in 8-lane `batch`/`compress` while preserving 100% parity with `std.crypto.hash.Blake3` and `!llvm`/endian fallbacks (`16 MiB best=4.176ms parity=true`).

### Track 4 (`std-compress-inflate-deflate`)

**`--owns`**: `packages/std/src/compress/`

- [x] Fix `inflate/raw_step.zx` + `block_fast_fused.zx` + `fused_table.zx` + `fused_fill.zx`: keep >12-bit litlen / >10-bit dist misses as single-symbol slow steps (`slow_step.zx`) that re-enter `inflateBlockFastFused` until EOB/`in_pos + 16 >= src.length`; rewrite `block_fast_fused.zx` with flat `f.*` updates, 2-step pipelined lookup per `loadU64Le` refill, no `loadVec32Padded`, and zero `IndexOutOfBounds`/`duplicate` checks in fused table building (skipping fused table for small blocks `< 256 B`).
- [x] Add unified-slab two-table hash-tagged matcher (`level_two_table.zx`) for deflate levels `3..6` (`0..32768` 4B hash + `32768..65536` 7B long hash with `ns -% old < 32768` tag rejection, `simd.boolMask32` 32B match extend, 1-step `at + 1` lazy lookahead, boundary inserts) plus upfront `IndexOutOfBounds` length guards in `emit_block.zx` / `huffman/`, preserving level `0..9` fuzz & interop parity while beating `gzip_enc_bin <= 1.06x` Blood (`gzip_enc_text <= 150 KB`).

### Track 5 (`std-csv-quoted-crlf-fast`)

**`--owns`**: `packages/std/src/csv/`

- [x] Add `crlf_mask: u64` to `CsvScanner` (`model.zx`, `init_scanner.zx`, `refill.zx`) computed once per 64B block, and handle both `Plain` (`quotes == 0`) and 2-quote `Quoted` (`carried_quotes == 0 && (q1 & (q1 -% 1)) == 0 && start + 1 < end && source[start] == quote && source[end - 1] == quote`) inline in `next_field.zx` with strict RFC 4180 parity.

## Orchestrator Closeout Checklist

- [x] Collect & kill all 5 workers, verify zero edits under `skills/blood-as-teacher/`, check `<= 360L` & `git diff --check`
- [x] Test & microbenchmark `crypto_blake3_core.zig` (`ReleaseFast`, 16 MiB `4.176 ms`, `parity=true`) + targeted pre-bootstrap tests (`packages/compiler`, `test-cz1`, `test-standard-{compress,utf,json}`)
- [x] Monolithic ReleaseSmall 3-stage `w652-stage1..3` (`stage2 == stage3`)
- [x] Rebuild `./zig-out/bin/zxc` with `$S3` & run full serial verification matrix (`packages/{compiler,pkgs,cli}` + all 13 `packages/test` steps)
- [x] 3x idle `smoke_stage1.py`, `audit_wave.py --wave-gate --check-serve --unreferenced-bin "$S3"`, `check_repo_rules.py`, `test_repo_rules.py` (run audits BEFORE cache pruning!), pin `w652-stage3`, update docs, commit (`feat(...)`) & push
- [x] Post-push isolated idle benchmarks (`utf8_validate_16mb,hex_decode,str_to_u64,blake3_16mb,sha256_16mb,f64_parse_and_fmt,hex_encode` + `BT-25` — verified `sha256_16mb` `4.573 vs 4.563 ms = 1.00x`, `blake3_16mb` `4.248 vs 4.180 ms = 1.02x` on `d7efa6752`)
