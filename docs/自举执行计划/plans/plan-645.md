# Plan 645: Compiler Wave — Zero-Copy POD `state_elements` & `DX-72` Constant Shift Bounds

> Prerequisite baseline: `w644-stage3` (`b6fa016e8`, `14,868,192 B` / `14.18 MiB`, SHA-256 `19c0cc0c4076c52e753f19791bbbd40c1a7ed3e580c50dba60cdc9e9cd6c1a6e`), `CODEX_DELEGATION=on` (`CODEX_SPEED_TIER=fast`, `high`, `CODEX_CONCURRENT=6`).
> Scope (`AR-31`): Compiler, `genz`, and tests ONLY (`skills/blood-as-teacher/` untouched; saved `brc_10m` benchmark edits staged in session scratch for Plan 646). Close `[x] DX-72` in `docs/todos_self_hosted.md` while keeping `DX-63` and `DX-68(2)` deferred (`[ ]`).

## Concurrent Implementation Tracks (Strict Disjoint `--owns`)

- [x] **Track A (`plan645-pod-state-elements`) — `--owns packages/genz/src/analysis/state/prune_state_elements.zx,packages/genz/src/analysis/state/select.rx,packages/test/tests/ownership/mut_lowering_test.zig`**:
    - Create `packages/genz/src/analysis/state/prune_state_elements.zx`: clear `state_elements[i]` when element type `child` satisfies `val_aliases_abi[child]` (so plain POD struct lists like `Entry[]` convert via O(1) `.view()`/`.fromSlice()` instead of per-iteration full-slice copies while keeping nested `List`, unboxed wrapper, `borrowed`, custom-layout, and `u8[][]` lists protected).
    - Wire `prune_state_elements` in `packages/genz/src/analysis/state/select.rx` after `origin_storage` and feed its output into `keys`.
    - Add positive zero-copy (`WorkerTable`-shaped `parallelMap` + merge loop) and soundness (nested `List` + 1-field unboxed scalar wrapper) regression tests in `packages/test/tests/ownership/mut_lowering_test.zig`.
    - Companion fix in `packages/genz/src/analysis/tasks/parallel/execute/mutation/{dispatch,place}.zx`: skip `.member` field access when projecting through a 1-field unboxed scalar wrapper struct (`state_active && selected[type_id] && unboxed[type_id]`).

- [x] **Track B (`plan645-dx72-shift-bounds`) — `--owns packages/compiler/src/zx/analysis/analyzer/expressions/operators,packages/compiler/tests/language/operators/invalid_test.zig,packages/test/tests/expressions/sj1_number_pilot/compiler_test.zig`**:
    - Create `packages/compiler/src/zx/analysis/analyzer/expressions/operators/shift_bounds.zx` checking compile-time constant shift amounts (`amount < bit_width(left_type)`) for scalar and vector shifts (`binary.zx`, `vector_binary.zx`), emitting diagnostics containing bit width and shift amount without changing runtime variable shift semantics.
    - Add positive/negative `u8`/`u16`/`u32`/`i32`/`u64`/`i64`/`Vec<u32, 4>` boundary tests in `invalid_test.zig` and `sj1_number_pilot/compiler_test.zig`; align `sj1_number_pilot/folded.zx` constant shifts to in-range equivalents (`% bit_width`) and refresh canonical formatting of `sj1_ops.zx`.

## Verification & Closeout Gate (Orchestrator)

- [x] **Stage 1 Build & Targeted Tests (`w645-stage1`)**: Format/lint modified `.zx`/`.rx`, build `w645-stage1` (`10.20s / 266MB`), pass `packages/compiler` `test` + `test-ownership-contracts` + `test-bitwise-wrapping` (`294/294`) + `test-simd-vectors` (`10/10`) + `test-state` + `test-ergonomics` (`140/140`).
- [x] **3-Stage Fixpoint & Idle Smoke (`w645-stage2 == w645-stage3`)**: Monolithic `-Dgenerated-partitions=0 -j1 --max-rss-mb 12288`, bit-exact SHA-256 `622f0f998d7311c5e928d20351292e104f6910c1b5434d35bf9dbb3074371cc2`, rebuilt root `./zig-out/bin/zxc` (`25,357,968 B`) + `packages/cli` (`35/35` + `31/31`) + `packages/pkgs` + `packages/compiler` (`399/399`) + `test-ownership-contracts` (`284/284`), and 3x idle `smoke_stage1.py` (`10.23s/253MB`, `10.28s/253MB`, `10.32s/255MB`).
- [x] **Cleanup, Audits, Commit & Push**: Pin `w645-stage3`, mark `[x] DX-72` in `docs/todos_self_hosted.md`, write `wave-645.md`, update `HANDOFF.md`, pass `audit_wave.py` + `check_repo_rules.py` + `test_repo_rules.py`, commit `feat(...)`, and push to `origin/master`.
