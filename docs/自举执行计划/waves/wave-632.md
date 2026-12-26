# Wave 632 Summary (`MVS-6` Compiler/GenZ Perf, Soundness & `DX-64`)

**Result**: Landed `callee_allocates` (`MutProject` + `mut_masks`), inline multi-group probing for `zx.Map` `setWithCap`/`getOrPutDefaultEntry`, ancestor-stack borrow cycle detection (`eligible_non_atomic.zx`), `MutProject` `bit_out_of_memory` effect tagging (`intrinsic.zx`), `cross_arena` scalar read-only call relaxation, `DX-64` (`ir_lookup` `none_id` guard, splitting 4 `owned/` modules <= 330L, `O(1)` `mut_bind_rhs` lint pass), and `bt17` loop-allocator regression tests (`PROD_ZIG: +0 -0`).

- **Metrics (3-Stage Bit-Exact Fixed Point, Smoke, & Isolated Bench)**:
    - Bootstrap: `w632-stage2 == w632-stage3` bit-exact (`17,435,584 B` / `16.63 MiB`, SHA-256 `c56be6245d594c512e86c2dd3cd8432b1aa66b06aa5737fc8c1907f8215bf7bb`).
    - 3x idle `smoke_stage1.py`: `10.67s / 268MB`, `10.66s / 267MB`, `10.71s / 266MB` (`ast_check=PASS`).
    - Isolated 8-row `run_bench.py`: `interner_100k` RSS cut **-42% fast / -50% safe** (`34.03 -> 19.86 MiB` fast, `52.02 -> 25.94 MiB` safe) via `zx_iteration_allocator` + `rewindRetainingCapacity()`; `nested_map_vec_mut` `2.718ms` (`0.40x` Blood), `forest_lru_64x64` `8.386ms` (`0.67x`), `alloc_churn_mixed` `10.403ms` (`0.72x`), `str_push` `0.425ms` (`0.96x`), `map_count_words` `5.079ms` (`0.96x`), `map_insert_u64` `14.828ms` (`1.21x`, `2.20 MiB`), `ast_enum_fold` `3.238ms` (`1.25x`, `4.39 MiB`); `failures=0`, `checksum_mismatches=0`, `golden_mismatches=0`.
- **Key Changes**:
    - `callee_allocates.zx` & `facts/collect{,_part}.rx`: excluded `mut`-parameter functions via `mut_masks` and recognized `MutProject`; `intrinsic.zx`: marked `MutProject` (`rhs != 0`) `bit_out_of_memory`.
    - `eligible_non_atomic.zx`: replaced type-intern-order `child_index >= parent_index` with true ancestor stack checks so union ABI stays order-independent.
    - `cross_arena.zx`: allowed scalar-returning calls with `use == Use.Read` to keep outer containers eligible for loop-iteration arenas.
    - `map_runtime/declarations/mutate/*`: upgraded `setWithCap` & `getOrPutDefaultEntry` fast paths to inline triangular multi-group probing.
    - `owned/` & `lint/` (`DX-64`): unified `ScopeBindingByRhs` with `decodeOptional` `fail-closed` guard, split `drop_{iter,scope_safe,target_origin,target_step}` <= 330L, and eliminated `O(N*S)` scan in `null_check.zx`; added 2 `bt17` loop-allocator tests.
- **Verification**: All 11 `packages/test` suites (`test-bt17` normal + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`, `test-map-set`, `test-mut`, `test-shortcut-lint`, `test-ownership-contracts`, `test-zc-zero-copy`, `test-function-updates`, `test-m2a`, `test-rt-debug`, `test-state`, `test-cz1`), `zxc format --check`, `zxc lint`, `zig fmt --check`, `test_repo_rules.py`, `check_repo_rules.py`, and `audit_wave.py --diagnosis-gate` (`AUDIT=PASS`, `EFF_RX_ZX: +205`, `new_files=4`, `PROD_ZIG: +0 -0`) passed.
