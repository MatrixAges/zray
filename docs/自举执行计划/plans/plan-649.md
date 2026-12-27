# Plan 649: Stdlib Performance Root-Cause Fixes (`BT-22`/`BT-23`/`BT-25`) & Compiler/Tooling (`DX-73`, `DX-75`)

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=on`, `CODEX_SPEED_TIER=fast` (`gpt-6.3-astra` `high` + `fast`), `AR-31` strict separation (compiler/stdlib/tests/scripts ONLY — ZERO edits to `skills/blood-as-teacher/` in this commit).
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w647-stage3/bin/zxc-bootstrap` (`14,835,296 B` / `14.15 MiB`, `SHA-256 79f1d628ad44ca73527813f6a6aa086050c464d6ca7023a41f0b4a9fbd74b79c`)
> **Approved Cohesive Host Files**: `packages/std/src/sys/crypto_blake3_core.zig`

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track 1 (`plan649-track1`)

**`--owns`**: `packages/std/src/sys/crypto_blake3_core.zig`, `packages/std/src/integer/parse_decimal_u64.zx`, `packages/std/src/encoding/hex_decode.zx`

- [x] Vectorize `SimdBlake3` batch loading/transpose (4x4 `@shuffle`), remove 16-vector round permutation spill via `comptime msg_schedule[7][16]u8`, and use 1-cycle NEON/AVX2 shuffles for vector `rotr16`/`rotr8` in `packages/std/src/sys/crypto_blake3_core.zig` (preserving exact parity tests).
- [x] Eliminate `IndexOutOfBounds` in `packages/std/src/integer/parse_decimal_u64.zx` (`while: s => s.valid && s.pos < raw.length && s.pos < 19`), switch to `simd.loadU64Le` / `simd.loadU32Le`, add `isEightDigits` (no `@ctz`), exact-`8`/`16` fast exits, and 4-digit SWAR path.
- [x] Upgrade `packages/std/src/encoding/hex_decode.zx` to 3-`tableLookup16` nibble decode+validation hoisted outside a 64B-unrolled (`2x` 16B output) SIMD loop + 32B loop + scalar tail, keeping exact `InvalidHex`/`InvalidCharacter` errors.

### Track 2 (`plan649-track2`)

**`--owns`**: `packages/std/src/json/stream`, `packages/std/src/compress/checksum/crc32_update.zx`, `packages/std/src/compress/inflate`, `packages/std/src/compress/deflate`

- [x] Eliminate per-line call/ws/bounds overhead in `packages/std/src/json/stream/` (`enter_object.zx`, `next_field.zx`, `scan_string.zx`, `read_string.zx`, `read_uint64.zx`) via inline fast ws checks, 1-shot 16B ASCII unescaped string fast path, inline digit loop + separator check, preserving 100% JSON RFC 8259 semantics.
- [x] Replace `.try_u32.or_zero` in `packages/std/src/compress/checksum/crc32_update.zx` with `.trunc_u32`.
- [x] Optimize `packages/std/src/compress/inflate/` (`block_fast.zx`, `match_copy.zx` & `bitreader.zx`): switch `bytes.readU64LeOrZero` -> `simd.loadU64Le`, `.try_u8.or_zero` -> `.trunc_u8`, single-branch `!first_is_lit` match dispatch, 32B unrolled `dist >= 16` / `dist == 1` loops, and `loadVec16(out_start - 16) + tableLookup16` for `2 <= dist <= 15` when `out_start >= 16`.
- [x] Optimize `packages/std/src/compress/deflate/`: eliminate `.slice()` allocations in `match/match_length.zx` via direct `simd.loadU64Le` SWAR loop, switch `find_best_match.zx` / `insert_span.zx` to `simd.loadU32Le` + `.trunc_u32`/`.trunc_u16` + hoisted bounds guards, inline `insertHashOnly` into `insert_span.zx` (removing obsolete `insert_hash.zx`), inline `probeNext` budget + `.trunc_u32` + `const src = in.src` in `level_chain.zx`, and switch `.try_u32.or_zero` -> `.trunc_u32` in `emit_sequences.zx`.

### Track 3 (`plan649-track3`)

**`--owns`**: `packages/genz/src/analysis/scope/bindings`, `packages/genz/src/analysis/loop_copy`, `packages/genz/src/analysis/uniqueness`, `packages/test/tests/ownership/mut_lowering_test.zig`

- [x] Fix `DX-75(1)`: pass `mutated_const_symbols` into `packages/genz/src/analysis/scope/bindings/{complete_binding.rx,publish_binding.zx}` (and tighten `alias_candidate.zx`/`prepare_scope.rx`/`run.rx`/`alias_borrowed.zx`) so `Scope` bindings for mutated locals emit `var` instead of `const`, preventing `&v.field` on immutable temporaries after branch mutation.
- [x] Fix `DX-75(2)`: pass `mut_symbols` into `packages/genz/src/analysis/loop_copy/classify_readonly.zx`, add `mut_capture.zx` + `resolve_witness.zx` (unwrapping `iteration_value` `Reference` bindings via `localBindings` and resolving live-snapshot post-loop/in-loop witnesses cleanly while keeping `<= 360` line cap), update `uniqueness/sites/iteration_site_consumes.zx` (`Role.observe` on `MutRef`), and reject discarded slice growth.
- [x] Add `DX-75(1)` & `DX-75(2)` positive (with zero-copy emitted Zig inspection) and negative regression tests to `packages/test/tests/ownership/mut_lowering_test.zig` (`23/23` pass).

### Track 4 (`plan649-track4`)

**`--owns`**: `scripts/smoke_stage1.py`, `scripts/test_repo_rules.py`

- [x] Fix `DX-73` in `scripts/smoke_stage1.py`: upgrade `_MAX_RSS_RE` / `_SMOKE_RSS_FALLBACK_RE` / `load_rss_history` to parse `w622..w647` space-separated `max_rss` and compact `smoke_stage1` multi/single-sample `MB`/`MiB` entries cleanly (stopping before `(`/`;` and ignoring signed deltas/binary sizes, without relaxing any threshold).
- [x] Add unit tests for legacy, compact multi-sample, compact single-sample, spurious prefix/delta filtering, and spike/climb curve failures in `scripts/test_repo_rules.py` (`29/29` pass).

## Orchestrator Closeout Checklist

- [x] Collect workers, kill subagents, verify zero edits under `skills/blood-as-teacher/`, run pre-bootstrap `crypto_blake3_core.zig` & `test_repo_rules.py` tests
- [x] Run monolithic ReleaseSmall 3-stage bit-exact `w649-stage1..3` (`stage2 == stage3`) and check binary size (`14,835,296 B` / `14.15 MiB`)
- [x] Rebuild `packages/cli`, `packages/pkgs`, and root `./zig-out/bin/zxc` (`32,281,904 B`) with `w649-stage3`
- [x] Run split test batches (`compiler`, `cli`, `pkgs`, `test-ownership-contracts`, `test-cz1`, `test-simd-vectors`, `test-simd-vectors-no-llvm`, `check-sj2-x86_64-v3`, `test-state`, `test-bt17`, `test-standard-utf`, `test-standard-json`, `test-standard-compress`, `test-standard-resources`)
- [x] Run 3x completely idle `smoke_stage1.py --bin "$S3"` and confirm fixed `DX-73` `rss_curve` output
- [x] Run `audit_wave.py --wave-gate --unreferenced-bin --check-serve`, `check_repo_rules.py`, `test_repo_rules.py`, update `[x] DX-73` / `[x] DX-75` in `docs/todos_self_hosted.md`, pin `w649-stage3`, finalize docs, commit (`feat(...)`) & push
- [ ] Post-push isolated idle benchmarks for `BT-22`, `BT-23`, `BT-25` against `./zig-out/bin/zxc` and hand back for `Plan 650`
