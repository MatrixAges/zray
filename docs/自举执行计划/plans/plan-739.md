# Wave 739 Plan — Close `DX-49` + `DX-148` (`arena_runtime` cross-arena guard + `calleeDetaches` summary + tests)

## Preconditions

- Pinned `stage0`: `.zig-cache/verification-tmp/w736-stage3/bin/zxc-bootstrap` (`17,051,648 B`, SHA-256 `130fd2aed6dc52bd58ba396b58347aeeaecb04f189bb1ce102a462d7c67d21c8`).
- Clean worktree on `master`; 0 worktrees; strictly `Workspace="inherit"`, `Model="Gemini Hydrogen (High)"`.
- Zero production `.zig` changes (`PROD_ZIG = +0/-0`); never touch `packages/website/`; subagents must NOT run `zig build`, `zxc build`, `zxc-bootstrap`, or global `zxc format --write`.

## Concurrent Implementation Tracks (Disjoint `--owns`)

### Track A — `arena_runtime` `LargeNode.owner`, `ownsPointer`, and Debug/Safe cross-arena `free` guard

- `--owns`: `packages/genz/src/analysis/arena_runtime/declarations/`
- [x] Expose `check: u32` (`comptime (builtin.mode == .debug or builtin.mode == .safe)`) in `model.zx` and `methods/debug/conditions.zx`.
- [x] Add `owner: usize` (`@intFromPtr(self)` / `0`) to `LargeNode` in `chunk_init.zx`, set in `prepend.zx`, and clear in `unlink.zx`.
- [x] Implement `ownsPointer` (covering `inline_buf`, `first` chunks, and `direct_head` `LargeNode`s) in `methods/free/owns_pointer.zx`, register in `declarations/build.zx`, and enforce cross-arena `@panic` guards under `env.debug.check` in `methods/free/free.zx` and `methods/free/small_free.zx` (ensuring `DX-148`: `owner_guard` sits outside `cache_start..cache_count` and solely under `branch(env.debug.check)`).

### Track B — `cross_arena` callee-detached summary & `run_layer.zx` deduplication

- `--owns`: `packages/genz/src/analysis/uniqueness/order/placement/call_detaches.zx`, `packages/genz/src/analysis/uniqueness/order/placement_observes.zx`, `packages/genz/src/analysis/uniqueness/flow/solve/run_layer.zx`
- [x] Implement sound, fail-closed `calleeDetaches` fixed-point analyzer in `placement/call_detaches.zx` (Capped <= 256 expressions, reusing `collectParamBindings` & `storageFree`).
- [x] Wire `calleeDetaches` into `placement_observes.zx` `ExpressionKind.Call` (non-mut pure/local store-free callees) so detached helper results return `Use.Read`.
- [x] Deduplicate `detachVisit` in `flow/solve/run_layer.zx`.

### Track C — Positive/negative tests for `DX-49(1)`, `DX-49(2)`, and `DX-148`

- `--owns`: `packages/test/tests/ownership/m5_arena_test.zig`, `packages/test/tests/ergonomics/m2b_parallel_map_test.zig`
- [x] Add `DX-49(1)` `ownsPointer`, cross-arena `free` panic tests, and `DX-148` generated-Zig single-occurrence check (`ownsPointer` outside `if (cache)`) in `m5_arena_test.zig` (using Zig 0.17 `.debug`/`.safe`).
- [x] Add `DX-49(2)` `parallelMap` detaching helper (`zx_scratch_allocator` used, `_ = zx_scratch_allocator;` absent) and forwarding soundness negative tests in `m2b_parallel_map_test.zig`.

## Serial Verification & Closure (Main Agent Only)

- [x] Kill all subagents; run Batch 1 (`packages/compiler` test + root `zig build` + `packages/cli` test) and Batch 2 (`test-ownership-contracts`, `test-m2b`, `test-bt17`, `test-mut`).
- [x] Rebuild monolithic `stage1` (`ReleaseSmall -Dgenerated-partitions=0 -Dstage0=.../w736-stage3/bin/zxc-bootstrap`), run idle `smoke_stage1.py --profile release-small-mono` and `--report-unreferenced --workspace`.
- [x] Check off `[x] DX-49` and `[x] DX-148` in `docs/todos_self_hosted.md`, update `plan-739.md`, write `wave-739.md`, update `HANDOFF.md`, pass `check_repo_rules.py` & `audit_wave.py --wave-gate`, commit (`feat(genz): ...`), and push `origin/master`.
