# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 204 = `genz` output-slot-sensitive `out_held` propagation + `slot_walk` zero-copy buffer reuse; Tier 2 fixpoint `w204-stage2 == w204-stage3` verified and promoted to pinned `stage0`)
> **Baseline Commit**: pending Wave 204 push on `master` (parent: `06fa27968`, Wave 203)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap` (`w204-stage2`, `12.47 MB`, SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/loop_copy.zig` (`-604L`), `packages/genz/src/zx/string_append.zig` (`-1,099L`), and `packages/genz/src/zx/map_runtime.zig` (`-2,044L`).
    - Checked **`[x]`** in `SH4-E`: `packages/compiler/src/rx/analysis/inference/object_closure/replay.zig` (`-347L`) & `packages/compiler/src/rx/analysis/inference/bindings.zig` (`-75L`).
    - Retired in `SH2-A` / `SH2-D` (Wave 202): `node/import_module.zig` (`-164L`), `zx/uniqueness/ahead.zig` (`-501L`), `zx/uniqueness/work.zig` (`-203L`); `driver.zig` & `visits.zig` slimmed (`-111L` / `-141L`).
    - Retired in `SH2-B` / `SH2-C` (Wave 203): `zx/statements/traversal/host.zig` (`-205L`), `zx/transform/execution.zig` (`-235L`), `zx/scope.zig` (`-217L`), `zx/scope/reuse.zig` (`-96L`), `zx/value_call/locals.zig` (`-119L`), and `zx/invocation/execute.zig` (`-295L`); slimmed `iteration_value/root.zig` (`-38L`), `expression_map.zig` (`-36L`), `lower.zig` (`-9L`).
    - Generator capability unlocked (Wave 204): output-slot-sensitive `out_held` (`O × I` matrix with empty fallback) + `slot_walk.zx` in-place buffer reuse in `packages/genz/src/analysis/uniqueness/flow/`.

## 2. Wave 204 Summary (`genz` Output-Slot-Sensitive `out_held` & `w204-stage2` Promotion)

- **Root-Cause Prerequisite for `SH4-D` + `SH4-F`**:
    - Archived initial `SH4-D` + `SH4-F` Pilot Slice 1 at `.zig-cache/verification-tmp/w204-sh4df-pilot1.patch` and `.zig-cache/verification-tmp/w204-sh4df-pilot1-untracked.tar.gz` after confirming `<Loop><Call module="iterate" /></Loop>` triggered false `zx_weaken_*` (`cap = 0`) because `flow/body` only tracked 1D function-wide `held`.
- **Changes**:
    - Added `out_held: bool[]` (`O × I` matrix when precise and `out_count * in_count <= 2048`, `[]` fallback otherwise) across `replay/ordered/model.zx`, `flow/initial/{model,row,summaries}.zx`, `flow/body/{model,slot_held,slot_check,slot_quick,slot_walk,invocation,text,analyze}`, `flow/solve/*`, `flow/memo/compatible.zx`, `retain/flow.zx`, and `memo/disk/*` (bumped magic to `zxc.uniqueness.memo.v19` + `+1L` in `zx/uniqueness/trace.zig`).
    - `slot_walk.zx` reuses `visited`, `expanded`, `pending`, `reached`, and `roots` buffers in-place across output slots with 0 `perf-loop-copy` warnings.
- **Tier 2 Verification**:
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap`: **`wall=6.41s max_rss=242MB bin=12.47MB STAGE1_SMOKE=PASS`** (`infer 2159ms, emit 3067ms, write 261ms`, down `-28 MB / -0.92s` vs unpooled `270 MB / 7.33s`, faster than `6.45s` `w198-stage2` baseline).
    - `execution/part_*` `zx_weaken_*` refs dropped from `1994` (`541` files) -> `1926` (`525` files).
    - `cmp w204-stage2 w204-stage3`: **`STAGE2_EQ_STAGE3=PASS`** (bitwise identical fixpoint).
    - `packages/compiler` `test test-rx` + `packages/test` (`test-midend-opt test-loop-string-copy test-ownership-contracts test-rx-inference test-persistent-cache test-map-set`): all PASS (exit 0; 5/5 `persistent-cache`).
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve --verbose`: `AUDIT=PASS` (`PROD_ZIG=+1 -0`, `EFF_RX_ZX=+422`, `unref=0`, `micro_wrap=0`, `REPO_RULES=PASS`).

## 3. Next Wave Target (`SH4-D` + `SH4-F`: `rx/analysis/inference/` + `project/constraints.zig`)

- Use promoted `-Dstage0="$PWD/.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap"`.
- Re-apply Pilot Slice 1 from `.zig-cache/verification-tmp/w204-sh4df-pilot1.patch` + `w204-sh4df-pilot1-untracked.tar.gz`, build `w205-pilot-stage1` using `w204-stage2`, verify `zx_weaken_*` elimination in `solve/iterate.rx` (`befa699bb308f909.zig`), and test `smoke_stage1.py` (`<= 255 MB / <= 7.0s`) + `packages/compiler` `test-rx`.
- Once Pilot Slice 1 is green, absorb `Collection` into `RxExecuteInference`, physically `git rm` `inference/{types,expression,nodes,scope,objects,sequences}.zig` + `project/constraints/step_scratch.zig` (targeting `~ -2,500L`, `DEL_FILES=7`), retire unused facade ops, and verify `--wave-gate` (`PROD_ZIG_NET <= -1,000`, `DEL_FILES >= 2`, `MAX_SINGLE <= +50`).
