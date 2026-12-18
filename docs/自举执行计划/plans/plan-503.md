# Wave 503 Plan — Close Final 5 `SJ-5` Workloads to >= 94% Parity & Close Out `SJ-5`

- **Parent Checklist**: [终局自举任务清单](../../todos_self_hosted.md) (`SJ-5` — Consistence & Non-Regression Quantitative Acceptance)
- **Previous**: [wave-502.md](../waves/wave-502.md) (`e80b7b9df`)
- **Stage0**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap`

## Parallel Tracks (`--owns` strictly disjoint)

- [x] **Track A (`w503_genz_ext`)**: First-principles external wrapper leaf inlining (`--owns`: `packages/genz/src/analysis/external/function_declaration.rx`, `packages/genz/src/analysis/external/function_rows.zx`)
    - Pure, infallible, zero-allocator, zero-IO/process, non-opaque external leaf wrappers now emit `inlined: true` (`_d2499871.call` inlined; `w503-stage1` `12.37 MB` / `wall=11.73s` / `max_rss=319MB`).
- [x] **Track B (`w503_ondemand_typed`)**: Trim `next_field.zx`, `read_uint64.zx`, `match_field.zx` (`--owns`: `packages/std/src/json/ondemand/next_field.zx`, `packages/std/src/json/ondemand/read_uint64.zx`, `packages/std/src/json/typed/match_field.zx`)
- [x] **Track C (`w503_tape_num`)**: Stage 2 Tape DOM + Number Fast-Path Cleanup (`--owns`: `packages/std/src/json/tape/parse_bytes.zx`, `packages/std/src/json/tape/read_number.zx`, `packages/std/src/json/number/scan_digits.zx`)
- [x] **Track D (`w503_run_bench`)**: Eliminate thermal carryover in `run_bench.py` (`--owns`: `skills/simd-json-benchmark/scripts/run_bench.py`)

## Round 2 Refinements (`--owns` strictly disjoint)

- [x] **Track E (`w503r2_fast_eq`)**: Inline `< 16B` fast path in `packages/std/src/bytes/fast.zig` (`pub inline fn equal` while keeping `equalLong` `@call(.never_inline, ...)`).
- [x] **Track F (`w503r2_ondemand`)**: Tested `target_clean` & flipped `hasNoSlash` in `find_field.zx`/`next_field.zx` (to be tuned in Round 3 based on `w503r2.s` disassembly).
- [x] **Track G (`w503r2_tape_scan`)**: Restored compact `fractionBlock` structure in `scan_digits.zx` (`canada` recovered to `2.103 GB/s`) and added GPR leaf `trimQuoteEnd` in `parse_bytes.zx` (`gsoc` tape hit `7.52 / 7.57 = 99.3%` PASS).
- [x] **Track H (`w503r2_run_bench`)**: Increased `--pause` default to `3.0s` and moved `citm_catalog.json`/`numbers.json` after parity datasets in `skills/simd-json-benchmark/scripts/run_bench.py`.

## Round 3 Refinements (`--owns` strictly disjoint)

- [x] **Track I (`w503r3_parse_bytes`)**: Eliminate fallible `isClosing` (`error!bool`) overhead at all 3 call sites in `packages/std/src/json/tape/parse_bytes.zx` (`<= 360` lines).
- [x] **Track J (`w503r3_ondemand`)**: Move `bytes.indexOfScalar` back out of `findField` prologue (`find_field.zx`), restore NEON `short_clean` first in `next_field.zx` (kept), and tested `(byte | 32)` in `skip_rest.zx` (reverted in Round 4).
- [x] **Track K (`w503r3_match_field`)**: Add loop-free single-`bytes.equals` fast path for `indices.length == 2` in `packages/std/src/json/typed/match_field.zx`.

## Round 4 Refinement

- [x] **Track L**: Restore `packages/std/src/json/ondemand/skip_rest.zx` to `HEAD` (3-instruction `i32[]` LUT loop; Round 4 isolated parity: `12/14 PASS`, all 3 tape passed `94.8%-96.7%`, leaving only `zray_ondemand` `92.8%` and `zray_typed_shuffled` `91.5%`).

## Round 5 Targeted OnDemand & Typed Optimization (`--owns` strictly disjoint)

- [x] **Track M (`w503r5_skip_uint`)**: Eliminated `integer.narrowSigned` error-union stall in `skip_rest.zx` (`69L -> 58L sp=[]`) and deleted redundant 53-line SWAR loop in `read_uint64_slow.zx` (`read_uint64` shrunk `414L -> 292L`).
- [x] **Track N (`w503r5_next_find`)**: Extended 32B check (`typed_shuffled` `91.3 -> 90.9 us`), but `failLoopAt` duplicated `rawKeyEquals` (`find_field` bloated `500L -> 795L`) and `next_field` stayed `278L` due to inlined `skip.zx`.

## Round 6 Cold-Path Separation & `find_field` Shrink (`--owns` strictly disjoint)

- [x] **Track O (`w503r6_next_split`)**: Split `next_field.zx` into a lean hot path tail-calling `next_field_slow.zx` (`zray_typed_shuffled` dropped `90.9 -> 87.1 us = 5.36 GB/s = 97.3%`, 13/14 PASS!).
- [x] **Track P (`w503r6_find_lean`)**: Shrunk `find_field.zx` (`795L -> 422L`), leaving only `zray_ondemand` (`84.9 us`) slightly below `94%` due to NEON `fmov` stalls and `equalLong` call on 21B `in_reply_to_status_id`.

## Round 7 Pure-GPR SWAR Backslash Check & `<=32B` Inline Equal

- [x] **Track Q (`w503r7_fast_eq_find`)**: `fast.zig` `16..32B` inline improved `zray_typed_shuffled` to `86.5 us = 5.40 GB/s = 98.1%` and `zray_tape (twitter)` to `120.7 us = 5.23 GB/s`, while SWAR `checkClean32` in `find_field.zx` was outlined to `_409901c0` costing 1,600 calls on `ondemand` (`86.6 us`).

## Round 8 Inline `hasNoSlash` & Flat Loop State in `find_field.zx`

- [x] **Track R (`w503r8_find_field`)**: Replaced outlined `checkClean32` with inline pure-GPR `hasNoSlash` (`zray_ondemand` dropped `86.6 -> 82.1 us = 7.69 GB/s` solo, `zray_typed_shuffled` hit `86.2 us = 5.42 GB/s = 94.5% PASS` in full run; only margin misses `ondemand 93.5%`, `tape twitter 93.97%`, and one-off `gsoc utf8` jitter vs solo `130.81 GB/s`).

## Round 9 Headroom Polish (`find_field` Loop Clean + `read_uint64` Unify)

- [x] **Track S (`w503r9_ondemand_trim`)**: Hoist `skipValue` back out of hot loop via scalar `start_pos` and unify single `hasNoSlash` call in `packages/std/src/json/ondemand/find_field.zx`; unify `9..19`-digit tail calculation in `packages/std/src/json/ondemand/read_uint64.zx` (Round 9 achieved 13/14 PASS twice in a row: `zray_ondemand 94.7%/94.4%`, `zray_typed_shuffled 95.4%/94.6%`, `zray_tape (canada) 95.7%`, `zray_tape (gsoc-2018) 95.7%`; only `zray_tape (twitter.json)` at `93.6%` / `120.2 us`).

## Round 10 Refinement (`--owns` strictly disjoint)

- [x] **Track T (`w503r10_tape_twitter`)**: Eliminate register spills & redundant work in Stage 2 Tape DOM (`--owns`: `packages/std/src/json/tape/parse_bytes.zx`, `packages/std/src/json/tape/decode_entry.zx`, `packages/std/src/json/tape/decode_long_entry.zx`).
    - Step A (`--cpu native`): 12/14 PASS (`zray_utf8 (canada) 98.9%`, `zray_tape (canada) 98.4%`, `zray_minify (twitter) 96.8%`, `zray_ondemand 94.2%`), leaving `zray_tape (twitter) 92.0%` due to `small_doc` (`x1`) forcing `indexes.ptr` (`[sp, #0x60]`) reload per iteration, plus `typed_shuffled` at `90.6%` during 16.2% `language_server` activity.

## Round 11 Refinement (`--owns` strictly disjoint)

- [x] **Track U (`w503r11_parse_bytes_spill`)**: Remove `small_doc` loop-live register (`x1`) and redundant `idx > index_mask` check in `packages/std/src/json/tape/parse_bytes.zx` to eliminate per-iteration `indexes.ptr` stack reload (`[sp, #0x60]`).
    - Achieved **13/14 PASS twice in a row** (`zray_tape (twitter)` `96.6%/95.8%`, `zray_tape (canada)` `95.2%/99.7%`, `zray_tape (gsoc)` `96.0%/95.9%`, `zray_typed_shuffled` `94.9%/94.9%`, `zray_minify (twitter)` `98.5%/98.8%`); only `zray_ondemand` remained at `93.3%/93.6%` (`7.66 GB/s`).

## Round 12 Refinement (`--owns` strictly disjoint)

- [x] **Track V (`w503r12_find_field_split`)**: Split `find_field.zx` into a zero-call leaf fast path tail-calling `find_field_slow.zx` (eliminating `sp=#0x180` / 10 callee-saved regs on 81% of `findField` calls) and shrink `skip_rest.zx` LUT `i32[] -> i8[]` (`1024 B -> 256 B`) (`--owns`: `packages/std/src/json/ondemand/find_field.zx`, `packages/std/src/json/ondemand/find_field_slow.zx`, `packages/std/src/json/ondemand/skip_rest.zx`).
    - `skip_rest.zx` reverted to `i32[]` (ZX lacks `i8[]`). `zray_tape (twitter)` hit `98.7%`, `zray_tape (canada)` `101.4%`, `zray_typed_shuffled` `96.8%`, while the `find_field_slow` split regressed `findField` `439L sp=#0x180 -> 499L sp=#0x190` (`zray_ondemand` `7.72 -> 7.60 GB/s`), so Track W reverts `find_field_slow.zx`.

## Round 13 Refinement (`--owns` strictly disjoint)

- [x] **Track W (`w503r13_stage1_ondemand`)**: Revert `find_field_slow.zx` split back to Round 9 single `find_field.zx`, inline `null` fast path in `packages/std/src/json/ondemand/read_null.zx` (eliminates ~90 out-of-line `literal` calls), and branch `if (slash.isZero)` in `packages/std/src/json/stage1/scan.zx` (skips 16 serial escape/slash_bit insns on 94% of `twitter.json` blocks) (`--owns`: `packages/std/src/json/ondemand/find_field.zx`, `packages/std/src/json/ondemand/find_field_slow.zx`, `packages/std/src/json/ondemand/read_null.zx`, `packages/std/src/json/stage1/scan.zx`).
    - Achieved **14/14 PASS** (`NON_REGRESSION_FLOORS=PASS`, range `94.5% - 120.3%`, parity checksum `n=100 text_b=30610 sum=13694000148677478330`).

## Serial Verification Gates

- [x] Rebuild `packages/cli` (`ReleaseSmall`, `-Dstage0`) + codegen litmus (`noinline=0`, `dupe=0`, `it_ar=0`, external leaf `inline`)
- [x] All 9 `packages/test` suites (`ReleaseSafe`, `-Dstage0`, includes 448 `simdjson-data` conformance cases)
- [x] `packages/compiler` unit tests (`ReleaseSmall`, `-Dstage0`)
- [x] `w503-stage1` bootstrap build (`12.37 MB <= 13.00 MB`) & idle `smoke_stage1.py` (`STAGE1_SMOKE=PASS wall=11.75s max_rss=318MB`)
- [x] `x86_64_v3` cross-compile check (`5.1M`)
- [x] Isolated `run_bench.py --assert-no-regression` (**14/14 >= 94.0%**: `94.5% - 120.3%` vs same-machine `zsimdjson`) + ARM64 NEON disassembly evidence (`tbl.16b=112`, `umaxv.16b=157`, `addp.16b=84`, `rbit=67`, `clz=94`, zero `bl _d2499871.call`)
- [x] Check `[x]` on `SJ-5` / `SJ` in `docs/todos_self_hosted.md`, repo rules & audit gate, commit & push
