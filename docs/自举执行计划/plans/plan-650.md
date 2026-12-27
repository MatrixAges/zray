# Plan 650: Close `DX-76` & Remaining `BT-22` / `BT-23` / `BT-25` Bottlenecks (`AR-31` Pure Compiler + Stdlib Wave)

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=on`, `CODEX_SPEED_TIER=fast` (`gpt-6.3-astra` `high` + `fast`), `AR-31` strict separation (ZERO edits under `skills/blood-as-teacher/` in this commit).
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w649-stage3/bin/zxc-bootstrap` (`14,835,296 B` / `14.15 MiB`, `SHA-256 aa49e31f1fa08e8dd7390ae3d45ba24546c02f131e4c9165cf0ad24141561eb9`)
> **Approved Cohesive Host Files**: `packages/std/src/simd_core.zig`, `packages/std/src/sys/crypto_blake3_core.zig`

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track 1 (`plan650-track1`)

**`--owns`**: `packages/genz/src/analysis/bounds`, `packages/genz/src/analysis/access/projection`, `packages/genz/src/analysis/expressions/read/raw_projection.zx`, `packages/test/tests/bounds`

- [x] Fix `DX-76(2)` cross-branch `Conditional` upper-bound intersection in `packages/genz/src/analysis/bounds/alias_facts.zx` (extracting branch facts `cond` / `!cond` for `yes` / `no`, deriving implied `LessEqLen` / `LessVar` per branch including `StaticLength`, `NonEmpty`, `LengthEqVar`, `UpperBound`, and subtraction-guarded addition bounds, and emitting their intersection).
- [x] Eliminate per-iteration `fromSlice(v, 0)` re-wrapping on captured readonly slices inside `while` loops via `packages/genz/src/analysis/access/projection/raw.zx` and `packages/genz/src/analysis/expressions/read/raw_projection.zx` while strictly preserving `state_symbols`, `iteration_stack`, and mutability guards (`mutable_symbols`, `mut_pointer_symbols`, `mut_entry_shadows`, `mutated_const_symbols`).
- [x] Add positive and negative soundness regression tests in `packages/test/tests/bounds/bounds_elimination_test.zig` and `packages/test/tests/bounds/bounds_soundness_test.zig` verifying `raw.length == 20 ? 19 : raw.length` eliminates `IndexOutOfBounds` and `fromSlice` in loops while `raw.length == 20 ? 21 : raw.length` preserves `IndexOutOfBounds`.

### Track 2 (`plan650-track2`)

**`--owns`**: `packages/std/src/bytes`, `packages/std/src/simd_core.zig`, `packages/std/src/sys/crypto_blake3_core.zig`

- [x] Fix `DX-76(1)` by switching `packages/std/src/bytes/read_u{32,64}_le{,_or_zero}.zx` to `simd.loadU{32,64}Le` while keeping `throw error.IndexOutOfBounds` guards on the checked variants (`read_u16_le.zx` left symmetric).
- [x] Fix `BT-23` BLAKE3 scalarized loads in `packages/std/src/sys/crypto_blake3_core.zig` (`@as(*align(1) const Quad, @ptrCast(...)).*` and direct output transpose stores avoiding scalar lane extraction).
- [x] Fix unaligned vector loads (`@as(*align(1) const ..., @ptrCast(...)).*` under `comptime llvm` while keeping `!llvm` fallback intact) and add AArch64 `pmull` `prefixXor64` in `packages/std/src/simd_core.zig`.

### Track 3 (`plan650-track3`)

**`--owns`**: `packages/std/src/encoding_std/decode_hex.zx`, `packages/std/src/integer/parse_decimal_u64.zx`

- [x] Fix `BT-22` real `std:encoding` hex decoder in `packages/std/src/encoding_std/decode_hex.zx` (64B unrolled 3-`tableLookup16` SIMD `decodeChunk` leaf + 32B tail loop + `s.pos + 1 < raw.length` infallible scalar tail, keeping exact error behavior).
- [x] Eliminate branch mispredictions and tail loop in `packages/std/src/integer/parse_decimal_u64.zx` via branch-minimized overlapping SWAR (`1..3`, `4..7`, `8..16`, `17..20`) with unsigned per-digit `> 9` checks and exact `u64.max` overflow validation.

### Track 4 (`plan650-track4`)

**`--owns`**: `packages/std/src/compress`

- [x] Optimize `packages/std/src/compress/inflate/{block_fast,match_copy,huffman}.zx` (`BT-22`/`BT-25`): unconditional invariant refill, single-dispatch literal/match path, parallel `bitbuf` shift chain, inline `dist >= 16 && len <= 16` copy in `block_fast.zx`, `<= 32` fast path and 2x16B `dist >= 16` loop in `match_copy.zx`, and bounds-clean `huffman.zx` loops.
- [x] Optimize `packages/std/src/compress/deflate/{level_chain,emit_block,match/{find_best_match,insert_span,match_length}}.zx` (`BT-25`): thread `min_len: s.prev_len`, 4-byte end filter (`end_u32`) + inline 8-byte XOR match length in `searchChain`, mutable table params and power-of-2 bitmasking in `insertSpan`, and bounds-clean frequency loops in `emitBlock`.

### Track 5 (`plan650-track5`)

**`--owns`**: `packages/std/src/csv`, `packages/std/src/json/stream`

- [x] Optimize `packages/std/src/csv/{model,init_scanner,refill,next_field}.zx` (`BT-25`): store `cr_mask` on `CsvScanner`, extract cold refill helper out of `nextField` hot path, fast-skip quote scan when unquoted, and replace `source[end] == cr_byte` with `cr_mask` test + `start`/`end` guards.
- [x] Optimize `packages/std/src/json/stream/{next_field,read_string,scan_string,read_uint64}.zx` (`BT-25`): inline 16B unescaped ASCII fast path in `read_string.zx`, `signedLteq16` in `scan_string.zx`, single `cur.pos` update in `next_field.zx`, and `,`/`}`-first terminator check in `read_uint64.zx`.

## Orchestrator Closeout Checklist

- [x] Collect workers, kill subagents, verify zero edits under `skills/blood-as-teacher/`, run `zig test -OReleaseFast packages/std/src/sys/crypto_blake3_core.zig`
- [x] Run monolithic ReleaseSmall 3-stage bit-exact `w650-stage1..3` (`stage2 == stage3`)
- [x] Rebuild `packages/cli`, `packages/pkgs`, and root `./zig-out/bin/zxc` with `w650-stage3`
- [x] Run split test batches (`compiler`, `cli`, `pkgs`, `test-bounds-proof`, `test-ownership-contracts`, `test-cz1`, `test-simd-vectors`, `test-simd-vectors-no-llvm`, `check-sj2-x86_64-v3`, `test-state`, `test-bt17`, plus one-by-one `test-standard-{utf,json,compress,resources}`)
- [x] Run 3x completely idle `smoke_stage1.py --bin "$S3"`
- [x] Run `audit_wave.py --wave-gate --unreferenced-bin --check-serve`, `check_repo_rules.py`, `test_repo_rules.py`, mark `[x] DX-76` in `docs/todos_self_hosted.md`, pin `w650-stage3`, finalize docs, commit (`feat(...)`) & push
- [ ] Post-push isolated idle benchmarks (`BT-22`, `BT-23`, `BT-25`) + `objdump` check
