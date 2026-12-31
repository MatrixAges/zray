# Plan 597: BT-16 `zx.Map` O(1) Swap-Remove & Fast Hash/Layout, Inline `reserveExclusive` + 2x Growth, and 8-bit MSD Radix Sort

## Goal

Implement `BT-16`:

- `zx.Map`: true `O(1)` swap-remove `delete` (and `O(1)` `len == 1` clear), `& bucket_mask` (zero `@rem`), branchless `h2` & probe stepping, `@memset` bucket clear, SplitMix64 integer hash + fast short-string/enum hash, single-probe `set`, single 64B-aligned merged `slots+ctrl` allocation, and `<= 16` small-table linear fast path (`bucket_mask == 0`).
- Slice growth & `push`: remove hard `noinline` on `reserveExclusive`, inline `current_cap != 0 and needed <= current_cap` fast path + `@branchHint(.cold)` `noinline` `reserveExclusiveRaw` with `2x` growth, and direct `ptr` indexing for single-element `push`.
- Integer sorting: automatic 8-bit MSD radix sort (`mem_runtime/sortSlice`) with `<= 32` insertion sort cutoff, uniform-byte skip, `N <= 4096` stack scatter, and `N > 4096` in-place American Flag scatter for `u8`/`i8`/`u16`/`i16`/`u32`/`i32`/`u64`/`i64` in `.sort()`.
- Bound benchmarks: `run_bench.py --group BT-16 --assert-target` & `run_subsystems.py --group BT-16 --assert-target`. Only tick `[x] BT-16` in `docs/todos_self_hosted.md` if BOTH pass; always record exact metrics cleanly.

## Step 1: Plan & Disjoint Parallel Tracks (`workspace="inherit"`, `Model="Gemini Hydrogen (High)"`)

### Track A (`OWNS: packages/genz/src/analysis/map_runtime/`)

- [x] Replace `@rem`/`@divTrunc` and branchy wrap/distance logic with `& bucket_mask`, `(idx +% 1) & mask`, `(cur -% base) & mask`, inlined `(@truncate(h >> 57)) | 128`, and `@memset(ctrl[0..bcount], 0)` across `h2.zx`, `probe_init.zx`, `probe_next.zx`, `probe_loop.zx`, `find_bucket.zx`, `rehash.zx`, `rehash_loops.zx`, `rehash_fill.zx`, `delete*.zx`, `set*.zx`.
- [x] Add comptime fast paths in `hash/key.zx` for `<= 64`-bit signed/unsigned integers (SplitMix64), enums, empty/short `<= 8B` strings, and one-shot `Wyhash.hash(0, key)` for `> 8B` strings, keeping streaming `Wyhash` for compound keys.
- [x] Merge `slots` and `ctrl` into a single 64B-aligned `alignedAlloc(u8, .fromByteUnits(64), bcount * 5)` allocation across `set_alloc.zx`, `set_insert.zx`, `cow_clone.zx`, and `promote_epoch_alloc.zx` (`bcount >= 32` power of two).
- [x] Implement `<= 16` small-table linear fast path (`bucket_mask == 0 && len > 0`) in `get.zx`, `has.zx`, `find_bucket.zx`, `set*.zx` (with `16 -> 17` promotion to 32 buckets), `delete*.zx`, and `promote_epoch*.zx`, plus single-probe `set` for hashed mode.
- [x] Replace `delete` `O(N)` entry shift + `O(B)` bucket scan with true `O(1)` swap-remove (`last_slot = res.len - 1`) and `O(1)` `len == 1` clear.

### Track B (`OWNS: packages/genz/src/analysis/growth/declarations/, packages/genz/src/analysis/collections/append/, packages/test/tests/core/bytes_index/root.zig`)

- [x] Remove `Method.ReserveExclusive => true` from `no_inline` in `growth/declarations/complete.zx` and add inline `current_cap != 0 and needed <= current_cap` fast path + `@branchHint(.cold)` cold slow path calling `reserveExclusiveRaw` in `reserve_exclusive.zx`.
- [x] Upgrade `reserve_capacity.zx` from `1.5x` to `2x` capacity growth and update white-box assertions in `packages/test/tests/core/bytes_index/root.zig`.
- [x] Emit direct pointer base in `collections/append/buffer.zx` when `in.source.push` is `true` so `push.zx` writes `(ptr)[old_len] = val` without a temporary slice.
- [x] Update `growth/declarations/copy_map*.zx` to handle `bucket_mask == 0 && len > 0` small-table mode without touching `ctrl`/`slots`, and use single 64B-aligned `slots+ctrl` allocation when copying hashed maps.

### Track C (`OWNS: packages/genz/src/analysis/mem_runtime/, packages/genz/src/analysis/collections/reorder/`)

- [x] Add `no_inline?: bool` support to `mem_runtime/ast/add_fn.zx`.
- [x] Implement 8-bit MSD radix sort (`sort_key.zx`, `sort_insertion.zx`, `sort_scatter.zx`, `sort_radix.zx`, `sort_slice.zx`) in `mem_runtime/` and wire it in `mem_runtime/build.rx` (`sortSlice(T, items, lessThan)`).
- [x] Switch `collections/reorder/mutate.zx` `.sort()` emission from `std.mem.sortUnstable` to `zx.mem.sortSlice` (keeping `std.mem.reverse` for `.reverse()`).

## Step 2: Serial Build, Unit/Codegen Tests & Round 1 Benchmarks

- [x] Kill all subagents on completion, then run serial builds & existing suites (`compiler`, `cli`, `test-core-bytes-index`, `test-collections-*`, `test-state-runtime`, `test-bounds-proof`, `test-dx46`).
- [x] Add `packages/test/tests/collections/bt16_runtime_opt_test.zig` (`test-bt16` in `packages/test/build.zig`) covering small-table `<=16`, `16->17` promotion, `O(1)` swap-remove `delete` + COW, zero `@rem` + 64B `alignedAlloc`, `reserveExclusive` fast path + `@branchHint(.cold)` + `push` direct indexing, and 8-bit MSD radix sort across all 8 integer widths + `string[]` fallback.
- [x] Inspect emitted Zig and run Round 1 `BT-16` benchmarks (`vec_push_pop` 0.62x, `vec_push` 0.69x, `wire_varint_codec` 1.04x; remaining pure BT-16 latency gaps: `bytes_push` 1.47x, `vec_sort_u64` 3.06x, `map_u64_lookup` 1.74x, `forest_lru_64x64` 1.26x, `zoekt_build` 1.91x).

## Step 3: Round 2 — Close Remaining Pure `BT-16` Latency Gaps (`workspace="inherit"`, `Model="Gemini Hydrogen (High)"`)

### Round 2 Track 1 (`OWNS: packages/genz/src/analysis/mem_runtime/`)

- [x] Replace 8-bit small scatter & `americanFlagScatter` with `radixOrderKey`, guarded `insertionSort`, fused `finishWindow`, 1-pass top-differing-bits stack MSD (`<= 256`/`1024`/`4096` -> `8`/`10`/`12` bits + `radixSortMsdBuf` skewed fallback), and IPS4o-style 6-bit (64-bucket) 64-item-block buffered in-place MSD (`ips64Step` + `radixSortMsdInplace`) sharing one stack `[4096]T` buffer (zero `@intCast`).

### Round 2 Track 2 (`OWNS: packages/genz/src/analysis/growth/, packages/genz/src/analysis/collections/append/`)

- [x] Add inline `zx.pushExclusive` + `@cold noinline pushExclusiveSlow` in `growth/` and route exclusive single-element `push` without pre-add overflow traps in `collections/append/`.
- [x] Set `elem_size == 1` minimum capacity to `64` in `reserve_capacity.zx` (`elem_size == 8` stays `8`), and update `copy_map*.zx` for SwissTable `Map` (`growth_left`, no `bucket_mask == 0` non-empty path).

### Round 2 Track 3 (`OWNS: packages/genz/src/analysis/map_runtime/`)

- [x] Upgrade `zx.Map` to 16-way SIMD SwissTable (`@Vector(16, u8)` + `@bitCast` u16 movemask, `EMPTY=0x80`, `DELETED=0xFE`, `h2=(h>>25)&0x7F`, `growth_left: u32` in 4B padding -> `@sizeOf == 40B`, `swarMix` ints/enums + `<= 16B` inline str hash, 4x growth `< 32768`, 87.5% max load `>= 131072`, loopless inline home-group `get`/`has`/`set` + `noinline getSlow`/`setSlow`, true `O(1)` SwissTable `delete`, clean unused files).

## Round 3 (Machine-Code Root-Cause Fixes)

### Round 3 Track 1 (`OWNS: packages/genz/src/analysis/growth/declarations/{push_exclusive.zx, push_exclusive_slow.zx, build.rx, complete.zx, model.zx, parameters.zx, result_type.zx}, packages/genz/src/analysis/growth/const.zx, packages/genz/src/analysis/bounds/{array_facts.zx, alias_facts.zx}`)

- [x] Replace `pushExclusiveSlow` call in `push_exclusive.zx` with direct cold call to `reserveExclusiveRaw` using scalar fields (eliminating pass-by-value `list` stack spill on hot `push` loops), remove `push_exclusive_slow.zx` and its `PushExclusiveSlow` wiring.
- [x] Unwrap `.sort().value` and `.reverse().value` (`TupleField` -> `ListOperation` with `Sort`/`Reverse`) in `bounds/array_facts.zx` and fall through empty `loopReturn` in `bounds/alias_facts.zx` so post-`.sort()` loops keep `StaticLength`/`SameLength` bounds proof.

### Round 3 Track 2 (`OWNS: packages/genz/src/analysis/map_runtime/`)

- [x] Fix `len <= 7` and `len <= 16` string hash avalanche in `hash/key_str_words.zx` (Blood `hash_short4` + `wy_fold` `@Int(.unsigned, 128)`), update `swarMix` multiplier to `15074714826152931221` (`0xd134_2543_de82_ef95`), and shift group index in `probe_init.zx` (`((@as(u32, @truncate(h)) << 4) & gmask)`).
- [x] Inline `get`, `has`, `set`, `hashKey`, and `eqlKey`, add inline `0..=16B` string equality in `eql/any_parts.zx` (and `eqlAny`), switch `matchByte` on `aarch64` to `@select` + `>> 4` + `@truncate` + `& 0x1111_1111_1111_1111` returning `u64` (with `ctzU32` `>> 2` on `aarch64` and `u64` `ms` types), and align `capacity.zx` thresholds (`262144` / `65536`).

### Round 3 Track 3 (`OWNS: packages/genz/src/analysis/mem_runtime/`)

- [x] Implement Blood 2-register branchless CMOV window in `finish_window.zx` (splitting helpers cleanly if needed, zero `@intCast`).
- [x] Add 4-lane parallel prefix sum + 4x unrolled count/scatter in `try_stack_msd/{count,scatter}.zx` and 4-accumulator unrolled `varies` in `radix_sort_small_buf.zx`.
- [x] Replace `disp: [64]T` 3-`memcpy` cycle swap with 64-element in-register swap loop in `ips64_step/phase2.zx`.

## Step 4: Final Build, Verification, Benchmarks & Closeout

- [x] Serial rebuild (`compiler`, `cli`, `packages/test` suites including `test-bt16` & `test-bounds-proof`), emit `vec_sort_u64.zig` to verify bounds proof after `.sort()`, and run isolated `run_bench.py --group BT-16 --assert-target` + `run_subsystems.py --group BT-16 --assert-target`.
- [x] Run 3x isolated `smoke_stage1.py` (`<= 12.0s / <= 1200 MB`), `node scripts/format.mjs`, scoped `zxc format --write` / `zxc lint`, `npm run format:check`, `npm run test:rules`, `check_repo_rules.py`, and `audit_wave.py`.

## Results

- Isolated BT-16 benchmarks (`0` checksum/golden mismatches): `vec_push_pop` `2.460ms` (`0.49x`), `vec_push` `0.842ms` (`0.45x`), `bytes_push` `0.839ms` (`0.99x`), `map_u64_lookup` `0.213ms` (`0.73x`, RSS `1.01x`), `map_insert_u64` `10.436ms` (`0.86x`), `map_str_insert` `0.825ms` (`0.92x`), `map_count_words` `6.686ms` (`1.28x`, RSS `0.96x`), `vec_sort_u64` `0.671ms` (`1.17x`), `forest_lru_64x64` `13.304ms` (`1.12x`), `wire_varint_codec` `7.464ms` (`1.11x`), `zoekt_build` `160.14ms` (`1.07x`, RSS `217.4` vs `310.9 MiB`), `zoekt_query` `4.43us` (`0.50x`).
- `[ ] BT-16` and `[ ] DX-43` remain honestly unticked in `docs/todos_self_hosted.md` awaiting downstream `BT-17` (loop scratch rewind / small-block slab), `BT-19` (SoA), `BT-21` (single-probe entry API), and `BT-25` (1BRC mmap/SIMD).
