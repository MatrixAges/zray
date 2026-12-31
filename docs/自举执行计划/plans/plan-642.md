# Plan 642: Persistent `ParallelPool`, Lock-Free `WorkerSlab`, and Unique `__zx_pm_work_N` Workers (`BT-24`)

> Prerequisite baseline: `w641-stage3` (`0f6abb1bc`, `14,786,112 B` / `14.10 MiB`, SHA-256 `0da2b214419ab682f6056c38d9a8b781c79b244fb3e86125f544fab51a27d1db`), 3x idle `smoke_stage1.py` `10.17–10.26s / 253–254 MB`, `CODEX_DELEGATION=on` (`CODEX_SPEED_TIER=fast`, `high`, `CODEX_CONCURRENT=6`).
> Scope: upgrade `parallelMap` runtime to a lazy persistent futex thread pool (`ParallelPool`) with re-entrant inline fallback, add per-worker lock-free `64 KiB` `WorkerSlab` allocation when backed by `zx.Arena`, fix nested/multiple `__zx_pm_work_N` worker name collisions, and add regression tests in `m2b_parallel_map_test.zig` (`PROD_ZIG: +0 -0`). Keep `MVS-6`, `BT-21`, `BT-24`, `BT-25` unchecked until Plan 643 (`BT-25` + `brc_10m`) also passes.

## Track 1 (Persistent `ParallelPool` & `WorkerSlab` — Codex `plan642-parallel-pool-and-slab`)

- [x] **`--owns packages/genz/src/analysis/parallel_map_runtime`**:
    - Add `emit_parallel_pool.zx` emitting `ParallelPool` (`ensureInit`, `workerLoop`, `dispatch`, `futexIo`, `noopTask`, `TaskFn`, `std.Io.Threaded.global_single_threaded.io()` futex wait/wake) with re-entrant `busy` atomic guard for inline fallback on nested `parallelMap`.
    - Add `emit_worker_slab.zx` emitting `WorkerSlab` (per-worker `64 KiB` bump slab with `inSlab`, fast-path `alloc`/`resize`/`remap`/`free`, and `backing` fallback for `> 16 KiB`).
    - Update `emit_worker_state.zx`, `emit_run_worker.zx`, `emit_worker_inner.zx` (`use_slab` field on `State`, `runErased` method, `WorkerSlab` instance in `runWorker` routed into `work(...)`).
    - Update `emit_parallel_path.zx`, `emit_parallel_finish.zx`, `emit_parallel_map.zx`, `prepare.zx`, `build.zx` (`State.use_slab = allocator.vtable == &Arena.vtable`, dispatch via `ParallelPool.dispatch` with fallback to `State.runWorker`, remove per-call `Thread.spawn`/`join` loop cleanly while preserving `SyncedAllocator` and `program_needs_parallel_map` gating).
    - Format (`zxc format --write`), `zxc lint`, and `git diff --check` owned files.
- [x] **Fix Track 1 (`plan642-slab-invariant-fix`, `--owns packages/genz/src/analysis/parallel_map_runtime`)**:
    - Fix retired-slab `free`/`resize`/`remap` partition invariant in `prepare_slab.zx`, `emit_worker_slab_alloc.zx` (`65472` B exact `64 KiB` slab), and `emit_worker_slab_memory.zx` (`is_direct = memory.len > 16384 or alignment.toByteUnits() > 64`; NEVER forward slab-sized blocks from retired slabs into `self.backing`; disallow `resize`/`remap` across the `16384` size-class boundary).

## Track 2 (Unique `__zx_pm_work_N` Worker Naming — Codex `plan642-pm-worker-name-unique`)

- [x] **`--owns packages/genz/src/analysis/expressions/driver/workers/exit.zx`**:
    - Update `exit.zx:39` `auxiliary_base` from `saved.auxiliary_base` to `worker_lower.auxiliary.tags.length` so sibling and nested `.parallelMap` calls in one module emit unique `__zx_pm_work_N` names.
    - Format (`zxc format --write`), `zxc lint`, and `git diff --check`.

## Track 3 (`BT-24` ParallelMap Tests — Codex `plan642-pm-tests`)

- [x] **`--owns packages/test/tests/ergonomics/m2b_parallel_map_test.zig`**:
    - Append `test "BT-24: nested and multiple parallelMap in one module emit unique worker names and execute cleanly"` (2 sibling + 1 nested `.parallelMap`, checking distinct `__zx_pm_work_0..2` and exact output).
    - Append `test "BT-24: persistent ParallelPool and WorkerSlab under zx.Arena produce exact output with zero leaks across repeated calls"` (`CountingAllocator` + 16 calls via `gen.execute(&arena, ...)`).
    - Run `zig ast-check` and `git diff --check`.
- [x] **Fix Track 2 (`plan642-slab-spill-test`, `--owns packages/test/tests/ergonomics/m2b_parallel_map_test.zig`)**:
    - Append `test "BT-24: WorkerSlab handles retired-slab Map/Slice growth and frees across 64KiB spill without crashing"` exercising `> 96 KiB` spill + 400+ key `Map` growth inside `.parallelMap` under `zx.Arena` with `CountingAllocator` zero-leak check.

## Track 4 (Orchestrator Fixed Point, Tests, Idle Smoke & Subsystem Benchmarks)

- [x] Kill workers, verify clean `run_codex.sh --list-active`, check `AGENTS.md` health date (`2026-12-26 11:05`), run `w641-stage3 --report-unreferenced --workspace` (`files=0 exports=0`).
- [x] Build `w642-stage1` and pass 7 core suites + `SCRUB+GUARD` `test-bt17` + `SCRUB+GUARD` `test-m2b` FIRST; then build `w642-stage2 -> w642-stage3` (`stage2 == stage3` bit-exact, `14,818,944 B` / `14.13 MiB`, SHA-256 `5c0ee149af0755fd9332fed969621585bdc040b615d404fe9434fce71f9b2f44`) and rebuild workspace (`packages/compiler`, `packages/pkgs`, `packages/cli`, root `zig build` -> `./zig-out/bin/zxc` `32,479,280 B`; `main/functions.zig` `20,211,199 B`, `execution/functions.zig` `19,360,538 B`).
- [x] Pass all 12 test suites in 4 sequential batches + `SCRUB+GUARD` `test-bt17` + `SCRUB+GUARD` `test-m2b`, 3x idle `smoke_stage1.py` (`10.14s / 255MB`, `10.15s / 253MB`, `10.22s / 253MB`), and isolated `run_subsystems.py --only tasks_par,brc_10m` (`tasks_par_packed` **`0.483ms` = `0.81x` Blood `0.598ms`, `9.38 MiB` = `0.62x` Blood `15.17 MiB`**; `tasks_par_nested` **`0.523ms / 9.64 MiB`**; `brc_10m` all 4 variants `ok=True sha_match=True`).
- [x] Pass `test_repo_rules.py`, `check_repo_rules.py`, and `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin`; update `.cleanup-keep`, clean stale bins, write `wave-642.md` & `HANDOFF.md`, commit & push cleanly.
