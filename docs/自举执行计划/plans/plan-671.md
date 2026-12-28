# Plan 671: Close BT-22 & BT-12 (`genz` Leaf Inlining / Bounds / Heap Provenance + `std:compress` Single-Table Branchless Fused Inflate)

## Round 1

- [x] **Track A (`--owns packages/genz/src/analysis/entry/, packages/genz/src/analysis/bounds/, packages/genz/src/analysis/heap/, packages/genz/src/analysis/inline/selection/find.zx`)**:
    - [x] Enable pure non-allocating leaf functions with `Kind.List` params/returns to emit `inline fn` in `entry/inlined.zx`.
    - [x] Step `bounds/entry_measure.zx` `minExprLen` through `ExpressionKind.ListUpdate`.
    - [x] Allow single-use (`call_counts[callee] == 1`) in-loop `updatesContainer` calls up to `loop_inline_budget` in `inline/selection/find.zx`.
    - [x] Support non-empty non-static `ExpressionKind.List` literals in `heap/{alloc_types,slot_fast,slot}.zx` cleanly with aliasing soundness preserved.
- [x] **Track B (`--owns packages/std/src/compress/inflate/`)**:
    - [x] Replace double table build & per-block heap churn with single combined `(totals, steps)` workspace + canonical Huffman descriptors + doubling-ladder `fillMainTable`.
    - [x] Implement branchless 2-step software-pipelined `block_fast_fused` / `block_fast_fused_steady`.
    - [x] Pre-allocate `base_cap + 1056` in `raw_step.zx`, preserve `btype == 1` fixed tables, remove dead files in `compress/inflate/`.
- [x] **Track C (`--owns packages/std/src/compress/deflate/const.zx, packages/test/tests/bounds/bounds_elimination_test.zig, packages/test/tests/bounds/bounds_soundness_test.zig`)**:
    - [x] Raise deflate block thresholds (`seq_buf_cap = 32768`, `max_block_bytes = 65536`) and add initial bounds/soundness regression tests.

## Round 2

- [x] **Track 1 (`--owns packages/genz/src/analysis/functions/body/execute/placement_request.zx, packages/genz/src/analysis/bounds/{prove_engine,prove_facts,alias_facts,array_facts}.zx, packages/test/tests/bounds/{bounds_elimination_test,bounds_soundness_test}.zig`)**:
    - [x] Pass `heap_first`/`heap_flags` unconditionally in `placement_request.zx` while keeping `current_fn` gated on `fn_active`.
    - [x] Thread `functions` through `prove_engine` -> `prove_facts` -> `alias_facts` -> `array_facts` and emit `FactKind.NonEmpty` for `ExpressionKind.Call` via `entryMeasure`.
    - [x] Add `nbody`-style elimination (`0` `IndexOutOfBounds` + `0` `zx.duplicate`) and aliased scalar-entry soundness regression tests.
- [x] **Track 2 (`--owns packages/std/src/compress/inflate/`)**:
    - [x] Replace `FixedArray` loop-state copies and `mut` slice aliasing in table builders/header decoder with reusable value-mode slice-backed `DynScratch` passed & returned cleanly (`0` `FixedArray` whole copies, `0` `zx.duplicate`, upfront bounds guards, reset only active entries).
    - [x] Simplify `pickBlockBits` in `raw_step.zx` (`rem_in >= 4000 => 12/10` without `eob_len` cap) and inline `dist >= 32` / `dist >= 16` match-copy loops in `block_fast_fused_steady.zx`.
    - [x] Keep every non-`*.const.zx` `.zx` file `<= 360L`, zero comments.
- [x] **Track 3 (`--owns packages/std/src/compress/deflate/`)**:
    - [x] Support multi-chunk (`65535 B`) stored-block fallback in `emit_block.zx` (and `bitwriter/`) and raise `const.zx` limits (`seq_buf_cap = 65536`, `block_flush_bytes = 524288`).
    - [x] Upgrade level 5–6 matcher with 4-way set-associative long hash bucket + 1-way short hash + lazy lookahead to tighten `coded_len` (`~135–148 KB` text, `<= 415 KB` bin) within encode time budgets.

## Round 3

- [x] **Track 1 (`--owns packages/std/src/encoding_std/utf8_valid.zx`)**:
    - [x] Add tight 128-byte inner ASCII fast-path loop inside `isValidUtf8` before checking 64-byte/pending blocks to restore `utf8_validate_16mb` (`<= 0.80x` Blood).
- [x] **Track 2 (`--owns packages/std/src/compress/inflate/`)**:
    - [x] Replace `emptyCode()`/`emptyDynScratch()` with optional `DynScratch?` (`no_dyn`) in `raw_step.zx` to restore pure heap provenance (`0` `zx.duplicate` in table builders).
    - [x] Collect all distance symbols `sym <= 29` in `collectShortDist`, guard `dbase >= mlen` in `fused_short.zx`, and switch `simd.loadVec32` to `simd.loadVec32Padded` in `block_fast_fused_steady.zx` and `block_fast_fused.zx`.
- [x] **Track 3 (`--owns packages/std/src/compress/deflate/`)**:
    - [x] Restore `seq_buf_cap = 32768`, `seq_flush_thresh = 32760`, `seq_hard_thresh = 32767` in `const.zx` (keeping 512 KiB `block_flush_bytes`).
    - [x] Replace separate 640 KB `short_tab`/`long_tab` in `level_two_table_wide.zx` with single 256 KB `slab` (`65536` `u32` = 16K x 2-way 4-byte short + 16K x 2-way 6-byte long + `& 65535` masks) for fast `gzip_enc_bin` and low RSS.
- [x] **Verification & Closeout** (per `docs/behavior_health_diagnosis.md` 2026-12-28 11:03 split — ship Rounds 1–5 verified milestone now; split final `gzip_dec_text` lazy-match closure cleanly to `plan-672`):
    - [x] Build `./zig-out/bin/zxc` (`ReleaseFast`, `31,337,472 B`), verify compiler + 7 test suites (`packages/compiler`, `test-bounds-proof`, `test-ownership-contracts`, `test-bt17`, `test-mut`, `test-standard-compress`, `test-standard-resources`), and clean 47 GB `packages/test/.zig-cache`.
    - [x] Verify `BT-22` BVR (`3/3`: `utf8_validate_16mb 0.70x`, `hex_decode 0.83x`, `str_to_u64 0.98x`), `BT-12` BVR (`9/9`: `nbody 0.93x`, all `0.58x..1.03x`), and `compress_gzip` (`gzip_enc_text 0.66x`, `gzip_enc_bin 0.98x`, `gzip_dec_bin 0.73x`, `gzip_dec_text 1.25x` with checksum `match=True` split to `plan-672`).
    - [x] Clean 3-stage `ReleaseSmall -Dgenerated-partitions=0` fixed point (`w671-stage2 == w671-stage3`, `15,229,376 B` / `14.52 MiB`, `SHA-256 bcde6544...`), 3x idle `smoke_stage1.py` (`10.44s/255MB`, `10.50s/256MB`, `10.55s/255MB`), rebuild `ReleaseFast`, promote `w671-stage3`, update docs (`DX-88` + `DX-86`), verify `AUDIT=PASS` & `REPO_RULES=PASS`, commit & push.

## Round 5

- [x] **Track 1 (`--owns packages/std/src/compress/deflate/const.zx, packages/std/src/compress/deflate/level_two_table_wide.zx`)**:
    - [x] Set `seq_buf_cap = 65536`, `seq_flush_thresh = 65520`, `seq_hard_thresh = 65535` in `const.zx` to drop `synthetic_text` to 2 blocks.
    - [x] Inline 4-way long shifts (`32768..65536`) and 2-way short shifts (`0..32768`) directly inside `compressTwoTableWide` (removing `insertLong(mut slab)` and `probeBucket` loop), add fast inline tag-rejection guards before calling pure `probeLong4`/`probeShort2`.
- [x] **Track 2 (`--owns packages/std/src/compress/inflate/`)**:
    - [x] Restore `dbase >= 32` fusion boundary in `fused_fill.zx` and `fused_short.zx`.
    - [x] Remove `zero32` / `f.pos` slack and duplicate 2nd `stp` in `block_fast_fused_steady.zx` and `block_fast_fused.zx` (single `simd.loadVec32` + `appendSliceAssumeCapacity` + `assumeCapacitySlice(dp + run)`, plus inline `dist == 1` in steady split-match).
    - [x] Switch `totals`/`steps` in `dynamic_step.zx` to `Array.withCapacity(5120)` (zero 45 KB memset), run `fillMainTable` before `fillBackTable` in `fused_table.zx`, and vectorize/unroll `doubleMain`/`doubleBack` in `fused_fill.zx` and `fused_back.zx`.

## Round 4

- [x] **Track 1 (`--owns packages/std/src/encoding_std/utf8_valid.zx`)**:
    - [x] Switch `isValidUtf8` (`>= 67` bytes) to Blood's doubling-run (`64B -> 65536B`) Keiser-Lemire inner loop with overlapping `(j, j+1, j+2, j+3)` loads and `cont = pair ^ (p2 -| 96) ^ (p3 -| 112)` (zero `ext`, zero per-64B ASCII/incomplete checks, keep `checkUtf8` for `< 67B` and initial 64B prefix).
- [x] **Track 2 (`--owns packages/std/src/compress/inflate/`)**:
    - [x] Replace `simd.loadVec32Padded` with `simd.loadVec32` in `block_fast_fused_steady.zx` and `block_fast_fused.zx` using `f.pos` + `f.out.length >= f.pos + 32` tail-slack invariant (`appendSliceAssumeCapacity(lane)` twice + `zero32` slack).
    - [x] Remove `DynScratch?` optionality in `raw_step.zx` by extracting `decodeStoredBlock` + `inflateWithDyn` once first dynamic block arrives, eliminating `zx.duplicate` in table builders.
- [x] **Track 3 (`--owns packages/std/src/compress/deflate/level_two_table_wide.zx`)**:
    - [x] Upgrade level 5–6 matcher inside the same 256 KB `slab[65536]` to 16K x 2-way 4-byte short (`0..32768`) + 8K x 4-way full 8-byte (`hash_long_mult`) long (`32768..65536`) with `probeBucket4`.
