# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 201 = `SH-4.2`/`SH-4.3` `rx/analysis` `GraphState` unification & `RxExecuteInference` consolidation)
> **Baseline Commit**: pending Wave 201 push on `master` (parent: `d1ffdb803`, Wave 200)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap` (`w198-stage2`, `12.00 MB`, SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/loop_copy.zig` (`-604L`), `packages/genz/src/zx/string_append.zig` (`-1,099L`), and `packages/genz/src/zx/map_runtime.zig` (`-2,044L`).
    - Checked **`[x]`** in `SH4-E`: `packages/compiler/src/rx/analysis/inference/object_closure/replay.zig` (`-347L`) & `packages/compiler/src/rx/analysis/inference/bindings.zig` (`-75L`) absorbed into `RxExecuteInference` + unified `GraphState` loop.
    - Remaining in `packages/compiler/src/rx/analysis/`: ~11,200L (`constraints.zig` ~1,017L, `prepare.zig` 926L, `flow.zig` 725L, `types.zig` 677L, `project.zig` 617L, `flow_compile.zig` 599L, `program.zig` 546L, etc.).
    - Next priority: **`SH-0` / `SH-1` (`pkgs` + `lint` + `dsl`)**, **`SH2-A`–`SH2-F`** (`packages/genz/src/zx/` remaining files), or continuing **`SH-4.2`/`SH-4.3`** (`rx/analysis/inference/types.zig` & `project/constraints.zig`).

## 2. Wave 201 Summary (`SH-4.2`/`SH-4.3` `rx/analysis` Unified `GraphState` + `RxExecuteInference`)

- **Unified `GraphState` & Loop Consolidation (`packages/compiler/src/rx/analysis/`)**:
    - Extended `NodeColumns` (`ranks`, `readiness_producers`) in `inference/solve/views.zx` and added `Graph.graphState(...)` in `inference/types.zig`.
    - Unified `Signatures`, `Collection`, `known`, `assignment/registration`, `unify`, `fields`, `optional`, `scalar`, and `scope` onto `GraphState` via zero-copy adapters, retiring `RxResolveIndex`, `RxKnownLookup`, and `RxObjectView` (along with their `unwrap_*`/`wrap_*` helpers and `index/immediate.rx`).
    - Physically `git rm` `inference/bindings.zig` (`-75L`) and `inference/object_closure/replay.zig` (`-347L`), and slimmed `sequences.zig` (`-230L`), `types.zig` (`-209L`), `constraints.zig` (`-66L`), `signatures.zig` (`-39L`), `project.zig` (`-33L`), `scope.zig` (`-11L`), and `nodes.zig` (`-1L`).
- **Verification & `--wave-gate` Proof of Work**:
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w201-pilot-stage1/bin/zxc-bootstrap`: `wall=5.82s max_rss=247MB bin=12.47MB STAGE1_SMOKE=PASS`.
    - `packages/compiler`: `zig build test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2` passed (exit 0); `zxc fmt --write`, `zxc lint`, `zig ast-check`, and `git diff --check` all passed.
    - `audit_wave.py`: `AUDIT=PASS POW=PASS`, `PROD_ZIG: +450 -1461 NET=-1011`, `DEL_FILES=2`, `MAX_SINGLE=-1 (nodes.zig)`, `SEED_NET=+0`, `EFF_RX_ZX=+1629 (new_files=44, unref=0, micro_wrap=0)`, `ptrCast=-9`, `op_switch=-2`, `REPO_RULES=PASS`.

## 3. Next Wave Target (`SH-0` / `SH-1` or `SH2-A`–`SH2-F` or `SH-4.2`/`SH-4.3`)

- Use `-Dstage0="$PWD/.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap"`.
- Notice `--wave-gate` requires **`PROD_ZIG_NET <= -1,000`** AND **`DELETED_PROD_ZIG >= 2`** (or `-1,800` for monolith single-file deletion). Pick orthogonal tracks meeting both thresholds while strictly preserving end-to-end `zray -> bin` cold/warm wall-clock time and peak RSS (`<= 260 MB / <= 9.25s` on `smoke_stage1.py`).
