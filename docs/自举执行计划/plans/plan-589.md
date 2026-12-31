# Plan 589 — `DX-37` (`ZXC_RT_*` Debug Unification & Cohesive Host Cap) + `DX-38(2)` Partial (`loop_copy` Reachable Spread Filter, Same-Type `.map()` & Cleanups)

- **Target Todos**: `[x] DX-37` and partial `DX-38(2)` in [docs/todos_self_hosted.md](../../todos_self_hosted.md) (`[ ] DX-38` remains open for path-insensitive `children`->`ensureDirs` summary, `BorrowedInput` COW downgrade in `secure_map`/`remove`, and pending user-confirmed `DX-38(3)`)
- **Gate Mode**: `--wave-gate` (zero new syntax, zero `stage0` rebuild; net prod Zig `-6` with 4 deleted fragmented Zig files in `packages/core/src/memory/`, `SEED_NET = 0`)
- **Pinned Stage0**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`-Dzig-archive=.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz` for CLI/test builds)
- **Delegation Mode**: `CODEX_DELEGATION=off` — 3 built-in `self` subagents (`Gemini Hydrogen (High)`, `Workspace="inherit"`) on strictly disjoint `--owns` tracks.

## Parallel Disjoint Tracks

- [x] **Track 589A — Shared `rt_debug_flags` AST Helper & Cohesive `packages/core/src/memory/debug_rt.zig` (`DX-37` Part 1)**
    - `--owns`: `packages/genz/src/analysis/rt_debug_flags`, `packages/genz/src/analysis/arena_runtime/declarations/methods/debug/flags.zx`, `packages/genz/src/analysis/store/epoch/rt_debug_flags.zx`, `packages/core/src/memory/debug_rt.zig`, `packages/core/src/memory/arena.zig`, deleted `packages/core/src/memory/{arena_debug_hooks,arena_scrub_hooks,guard_pages,guard_registry}.zig`, `packages/test/tests/core/arena_test.zig`, `packages/test/tests/runtime/rt_debug_test.ts`
- [x] **Track 589B — `audit_wave.py` Cohesive Consolidation & Diagnosis Host Cap + Unit Tests (`DX-37` Part 2)**
    - `--owns`: `skills/codex-executor/scripts/audit_wave.py`, `scripts/test_repo_rules.py`
- [x] **Track 589C — `loop_copy` Reachable Spread Filter, Same-Type `.map()` Strict Fix, Verified `copy(...)` Cleanups & Ownership Tests (`DX-38(2)` Partial)**
    - `--owns`: `packages/genz/src/analysis/loop_copy/{find_subsequent_ref,subsequent_witness,classify_expr,inspect_expr}.zx`, `packages/compiler/src/rx/analysis/context/remap_cap_types.zx`, `packages/std/src/test_doubles/fs/{put,chmod}.zx`, `packages/std/src/test_doubles/log/append_entry.zx`, `packages/test/src/verify/fsm/push_transition.zx`, `packages/test/tests/ownership/returns_test.zig` (restored snapshot-safe `ensure_dirs.zx`, `remove.zx`, `secure_map/{set,delete}.zx` for `bt8_security` / `rename_path` callers; 14 redundant `copy(...)` + `fresh` reordering cleaned).

## Verification Results (Main Orchestrator Serial)

1. `packages/compiler` `zig build test` & `bootstrap-stage -Doptimize=ReleaseSmall`: PASS.
2. `python3 scripts/smoke_stage1.py`: `wall=11.60s max_rss=425MB bin=14.60MB STAGE1_SMOKE=PASS`.
3. `packages/cli` `zig build` & `zig build test` (with `-Dzig-archive=...`): PASS.
4. `packages/test`: `test-ownership-contracts` (161/161 PASS), `test-function-updates` PASS, `test-arena` PASS, `test-rt-debug` PASS, `test-m4` PASS, `test-verify` (8/8 PASS), `test-standard-test-doubles` (9/9 PASS), `test-standard-bt8-security` (4/4 PASS).
5. `zxc format --write` / `zxc lint`, `node scripts/format.mjs`, `pnpm run format:check`, `pnpm run test:rules` (55/55 OK), `check_repo_rules.py --base HEAD --check-serve` (`REPO_RULES=PASS`), `audit_wave.py --base HEAD --wave-gate --check-serve` (`AUDIT=PASS PLAN=OK`, `PROD_ZIG=+172/-178 NET=-6 DEL_FILES=4 SEED_NET=+0`).
