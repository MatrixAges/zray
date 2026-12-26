# Plan 641: Nested `zx.Arena` Root `pool` Sharing, `DX-68(1)` `branchCols` Dedup, and `interner_100k` Parity

> Prerequisite baseline: `w640-stage3` (`cbdb0befe`, `14,802,528 B` / `14.12 MiB`, SHA-256 `8b80ddd3d556c5779aaeb6dbc210a03266cf92f91cddec63d24f00102e14e3b9`), 3x idle `smoke_stage1.py` `10.16–10.21s / 252–253 MB`, `CODEX_DELEGATION=on` (`CODEX_SPEED_TIER=fast`, `high`, `CODEX_CONCURRENT=6`).
> Scope: (1) unwrap nested `zx.Arena.init(parent.allocator())` onto root `child` allocator with shared `pool: ?*@This()` `large_cache`, (2) complete `DX-68(1)` by extracting shared `ast/emit/branch_cols.zx` for `branch.zx` and `mem_runtime/ast/fold_branches.zx`, and (3) fix `interner_100k`'s Blood key-generator parity (`gen_keys_a`) and add nested `zx.Arena` pool unit tests in `bt17_memory_model_test.zig` (`PROD_ZIG: +0 -0`). Keep `MVS-6` and `BT-21` unchecked until `brc_10m` (`Plan 642`) also passes.

## Track 1 (Nested `zx.Arena` Root `pool` Sharing — Codex `plan641-arena-nested-pool`)

- [x] **`--owns packages/genz/src/analysis/arena_runtime`**:
    - Add `opt_this_ptr: u32` to `declarations/model.zx` (`Symbols`) and build it in `declarations/prepare.zx`.
    - Add `pool: ?*@This() = null` field to `zx.Arena` in `declarations/methods/finish.zx`.
    - Update `declarations/methods/lifecycle/chunk_init.zx` (`fn init`) to detect `child.vtable == &vtable` and unwrap `{ .child = parent.child, .pool = parent.pool orelse parent }`.
    - Update `declarations/methods/alloc/large_alloc.zx` (`takeSlab`) and `declarations/methods/free/free.zx` (`cacheSlab`) to operate on `const cache_owner = self.pool orelse self;`.
    - Update `declarations/methods/large_node/clear_direct.zx` (`fn clearDirect(self: *@This(), recycle: bool)`) to recycle `(32 KiB, 4 MiB]` power-of-2 slabs into `self.pool.?.large_cache` when `recycle && env.debug.cache && self.pool != null` within `large_cache_limit_bytes` (saving `direct = dnode.next` before mutating `dnode.next`).
    - Update `declarations/methods/lifecycle/deinit.zx` (`clearDirect(self.pool != null)`) and `declarations/methods/lifecycle/reset.zx` (`clearDirect(self.pool != null and limit > 0)`).
    - Format (`zxc format --write`), `zxc lint`, and `git diff --check` owned files.

## Track 2 (`DX-68(1)` `branchCols` Deduplication — Codex `plan641-dx68-branch-cols`)

- [x] **`--owns packages/genz/src/ast/emit,packages/genz/src/analysis/mem_runtime/ast/fold_branches.zx`**:
    - Create `packages/genz/src/ast/emit/branch_cols.zx` exporting `branchCols(mut stmts: StatementColumns, base: u32, spec: BranchSpec): bool` with the `max_u32` guard and 10 column pushes.
    - Export `branchCols` in `packages/genz/src/ast/emit/index.zx` (alphabetical order).
    - Delegate `packages/genz/src/ast/emit/branch.zx` to `branchCols` (setting `ctx.valid = false` on overflow).
    - Replace local `emitBranchCols` in `packages/genz/src/analysis/mem_runtime/ast/fold_branches.zx` with `branchCols` from `@/ast/emit`.
    - Format (`zxc format --write`), `zxc lint`, and `git diff --check` owned files.

## Track 3 (`interner_100k` Blood Key Parity & Nested Arena Tests — Codex `plan641-interner-parity-and-tests`)

- [x] **`--owns skills/blood-as-teacher/zray_bench/rows/gen_keys_a.zx,skills/blood-as-teacher/zray_bench/dispatch_ext4.zx,packages/test/tests/ownership/bt17_memory_model_test.zig`**:
    - Add `skills/blood-as-teacher/zray_bench/rows/gen_keys_a.zx` matching Blood `gen_keys_a` (`"k0".."k99999"`).
    - Switch `interner_100k` in `skills/blood-as-teacher/zray_bench/dispatch_ext4.zx` from `genMapKeys(100000)` to `genKeysA(100000)` (leaving `dispatch.zx` and `gen_map_keys.zx` intact).
    - Append `"BT-17: nested zx.Arena unwraps root child and shares large_cache without double-rounding"` to `bt17_memory_model_test.zig`.
    - Format `.zx` files (`zxc format --write`), run `zig ast-check` on `bt17_memory_model_test.zig`, and `git diff --check`.

## Track 4 (Orchestrator Fixed Point, Tests, Idle Smoke/Blood Benchmarks & Closeout)

- [x] Kill workers, verify clean `run_codex.sh --list-active`, check `AGENTS.md` health date (`2026-12-26 11:05`), run `w640-stage3 --report-unreferenced --workspace` (`files=0 exports=0`).
- [x] Build `w641-stage1` and pass 7 core suites + `SCRUB+GUARD` `test-bt17` FIRST; then build `w641-stage2 -> w641-stage3` (`stage2 == stage3` bit-exact, `14,786,112 B` / `14.10 MiB`, SHA-256 `0da2b214419ab682f6056c38d9a8b781c79b244fb3e86125f544fab51a27d1db`) and rebuild workspace (`packages/compiler`, `packages/pkgs`, `packages/cli`, root `zig build` -> `./zig-out/bin/zxc` `32,411,056 B`; `main/functions.zig` `20,140,749 B`, `execution/functions.zig` `19,290,074 B`).
- [x] Pass all 12 test suites in 4 sequential batches + `SCRUB+GUARD` `test-bt17`, 3x idle `smoke_stage1.py` (`10.17s / 253MB`, `10.26s / 254MB`, `10.18s / 253MB`), `run_bench.py --assert-target` across all 7 non-1BRC `MVS-6` rows + `--group BT-21` (`0` failures, `0` checksum mismatches; `interner_100k` `0.361ms` / `0.85x` Blood, `12.62 MiB` / `1.49x` Blood, `989` page reclaims, `104.2M` instr vs Blood `115.6M`; `map_insert_u64` `0.81x` / `0.90x` Blood; `forest_lru_64x64` `0.67x` / `1.26x` Blood).
- [x] Pass `test_repo_rules.py`, `check_repo_rules.py`, and `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin`; update `.cleanup-keep`, clean stale bins, write `wave-641.md` & `HANDOFF.md`, commit & push cleanly.
