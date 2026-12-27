# Plan 643: Compiler/Runtime/`std` Capabilities (`DX-69`, `BT-24(3)`, `BT-25(1)+(1b)`)

> Prerequisite baseline: `w642-stage3` (`5f26c8ad3`, `14,818,944 B` / `14.13 MiB`, SHA-256 `5c0ee149af0755fd9332fed969621585bdc040b615d404fe9434fce71f9b2f44`), `CODEX_DELEGATION=on` (`CODEX_SPEED_TIER=fast`, `high`, `CODEX_CONCURRENT=6`).
> Scope (`AR-31` clean commit separation): compiler, `Arena` runtime, `std:fs`/`std:sys`/`std:simd`, and regression tests ONLY — do NOT edit benchmark sources (`subsystems/zray_sub/*`) in Plan 643; that moves to Plan 644 once this commit lands. Keep `MVS-6`, `BT-21`, `BT-24`, `BT-25` unchecked until Plan 644 benchmark sign-off; keep `DX-69` as `[ ]` (`(1)+(2)` done, `(2a)/(3)` remaining per 19:08 health check) and mark `[x] DX-70` (all 3 sub-items completed and 3-stage verified).

## Track A (`DX-69(1)+(2)` — Shared `branchIf` & Exact `ParallelPool` Wakeup)

- [x] **`--owns packages/genz/src/ast/emit packages/genz/src/analysis/parallel_map_runtime`** (`plan643-a-pool-branchif`):
    - Move `branch_if.zx` from `packages/genz/src/analysis/parallel_map_runtime/ast/` to `packages/genz/src/ast/emit/branch_if.zx`, export `branchIf` from `packages/genz/src/ast/emit/index.zx`, delete `parallel_map_runtime/ast/branch_if.zx`, remove its re-export from `parallel_map_runtime/ast/index.zx`, and switch the 6 caller files in `parallel_map_runtime/` to import `branchIf` from `@/ast/emit`.
    - Upgrade `ParallelPool` in `parallel_map_runtime/` for exact `bg` wakeup: keep `bg` thread worker slot IDs clean (`slots: Atomic(u32)` CAS/bitmask claim or exact bounded wakeup of `@min(bg_count, want_workers - 1)` dormant workers) so small `items.len` does not thundering-herd wake idle workers; preserve zero leaks, re-entrant inline fallback, and deterministic worker execution.
    - Format (`zxc format --write`), `zxc lint`, and `git diff --check`.

## Track B (`BT-25(1)` — `Arena.MappedNode` + Zero-Copy `mmap` `std:fs` + `std:simd` Helpers)

- [x] **`--owns packages/genz/src/analysis/arena_runtime/declarations packages/std/src/sys packages/std/interfaces packages/std/src/fs_std packages/std/src/test_doubles/fs packages/std/src/simd_core.zig packages/std/src/simd_with_abi.zig`** (`plan643-b-mmap-simd` + Fix B1 `mapFileWith` wiring & fold into `io_files.zig` / `simd.zig` / `adapter.zig` / `cli/build/standard.zig`):
    - Add `MappedNode` intrusive/linked registry to `Arena` in `arena_runtime/declarations/`: register aligned POSIX `mmap` regions via `Arena.registerMappedIfArena(allocator, ptr, len)` (no-op returning `false` when `allocator` is not `Arena`, or clean `munmap` on `deinit` and `reset` BEFORE `scrubInline`/direct frees). Guard `MappedNode` cleanup without regressing `SCRUB+GUARD`.
    - Add `mapFile` / `mapFileBytes` in `std:sys` (`io_files.zig` + `io.zig` + `interfaces/sys/io.d.zx`) using Zig 0.17.1 `file.length(io)` + `std.posix.mmap(null, len, .{ .READ = true }, .{ .TYPE = .PRIVATE }, file.handle, 0)` + `posix.madvise(..., posix.MADV.SEQUENTIAL)` registered on `Arena` when backed by `zx.Arena` (guarded via `comptime` check so `stage0` compiles and non-Arena/tiny/empty/non-regular files cleanly fall back to `readFileAlloc`).
    - Expose `fs.mapFile(path: string): Result<string, IoError>` and `fs.mapFileBytes(path: string): Result<u8[], IoError>` in `std:fs` (`fs_std/`) and matching parity in `std:test/fs` (`test_doubles/fs/`). (`mapFile` validates UTF-8 via SIMD/UTF-8 check or delegates to existing validation cleanly without duplicating UTF-8 logic.)
    - Add `boolMask32`, `loadU32Le`, `loadU64Le` to `packages/std/src/simd_core.zig`, `simd_with_abi.zig`, and `packages/std/interfaces/simd.d.zx`.
    - Run `zig ast-check`, per-file `zxc format --write`, `zxc lint`, and `git diff --check`.

## Track C (`BT-24(3)` — Zero-Rebuild `[][]T` Loop Projection on `Reference` & Derived Locals)

- [x] **`--owns packages/genz/src/analysis/access/projection packages/genz/src/analysis/expressions/read`** (`plan643-c-raw-slice-loop` + Fix C1/C2 `route.zx` & `list.zx`):
    - Investigate and fix why iterating/indexing `in: Row[][]`, `const parts = in.parts`, helper-returned `Row[][]`, or struct-field local `[][]T` inside `loop` still triggers `Represented` materialization (`allocator.alloc(val_*, o.len)` + element conversion loop) on every loop condition check and indexing step, whereas `in.parts` emits direct `in.parts.ptr[@intCast(i)]` (`Field(Reference(in))` non-Represented anchor).
    - Ensure raw `Reference` (and derived local/parameter `[][]T` values) route cleanly through zero-copy `rawProjection` / `read/path` / `list` without breaking `State` isolation, ownership checks, or mutability safety.
    - Format (`zxc format --write`), `zxc lint`, and `git diff --check`.

## Track D (`BT-25(1b)` — Sound ASCII-Boundary `string.slice` UTF-8 Check Elimination)

- [x] **`--owns packages/genz/src/analysis/collections`** (`plan643-d-ascii-slice-check` + `dispatch_resume_values.rx` `evidence` wiring):
    - Propagate sound 1-byte / ASCII-boundary index facts in `collections` (`slice/model.zx`, `slice/boundary.zx`, `workflow/prepare_operation.zx`, etc.) so `string.slice(start, end)` omits redundant `InvalidUtf8Boundary` runtime checks when `start` or `end` is statically known to be `0`, `target.length`, or proven adjacent to a validated single-byte ASCII byte (`<= 0x7F`) such as `indexOf` on an ASCII needle/byte literal (`0x0A`, `0x3B`, etc.) or `idx + 1`.
    - Keep full runtime UTF-8 boundary checks for all unproven dynamic indices and non-ASCII needles/offsets.
    - Format (`zxc format --write`), `zxc lint`, and `git diff --check`.

## Track E (Orchestrator Stage-1 Probe, Regression Tests, Fixpoint & Closeout)

- [x] **Orchestrator Stage-1 Build & Generated-Code Inspection**:
    - Kill A–D workers, verify `run_codex.sh --list-active` is clean, clear both `.zig-cache/bootstrap-functions` caches, build `w643-stage1` (`ReleaseSmall`, `stage0=w642-stage3`) and root `./zig-out/bin/zxc`.
    - Inspect emitted Zig for `[][]T` loop (`zero allocator.alloc`), `mapFile` + `Arena.registerMappedIfArena`, `ParallelPool` exact wakeup, and ASCII `string.slice` (`zero InvalidUtf8Boundary` on proven ASCII boundaries).
- [x] **Track E Regression Tests (`--owns packages/test/tests/ergonomics/m2b_parallel_map_test.zig packages/test/tests/ownership/bt17_memory_model_test.zig packages/test/tests/ownership/zc1_projection_test.zig packages/test/tests/std`)** (`plan643-e-tests`):
    - Add unit/E2E regression tests covering `ParallelPool` partial wakeup & multi-wave reuse, `Arena` + `mapFile`/`mapFileBytes` (`deinit` + `reset` + `SCRUB+GUARD` + `std:test/fs` parity + `std:simd` `boolMask32`/`loadU32Le`/`loadU64Le`), zero-rebuild `[][]T` `loop` codegen (`in: Row[][]`, `const parts = ...`, `parallelMap` result loop), and sound ASCII-boundary `string.slice` check elimination (positive omission + negative multi-byte preservation).
    - Also resolved 3 uncovered runtime/compiler issues during Track E verification: disabled ABI unreachable type pruning when `<State>` slots exist (`packages/compiler/src/backends/zig/modules.zig:107`), rooted `txn_sym` bindings as `func_escape` in `uniqueness/order` (`placement_{model,observes,prefilter,retained}.zx`, `lower_with_plan.rx`, `placement_request.zx`, `ordered_placement.zx`), and kept `parsed` arena alive across `ensureCompiled` in `packages/compiler/src/rx/analysis/project/mixed/listeners.zig` (`ZXC_RT_SCRUB=1` `S5b-2` UAF).
- [x] **Verification Gate**:
    - Ran `stage1` targeted suites, 3-stage bit-exact fixpoint (`w643-stage2 == w643-stage3` SHA-256 `0d2155e9...`), `compiler`/`pkgs`/`cli` + all 14 `packages/test` suites + `SCRUB+GUARD` (`test-bt17`, `test-m2b`) + `SCRUB` (`test-standard-test-doubles`, `test-state-runtime`), 3x idle `smoke_stage1.py`, `audit_wave.py --wave-gate`, and `check_repo_rules.py` / `test_repo_rules.py`.
    - Pin `w643-stage3`, update `wave-643.md` / `HANDOFF.md` / `todos_self_hosted.md` (`DX-69` partial `[ ]`, `[x] DX-70`), commit cleanly with `feat(...)`, and push.
