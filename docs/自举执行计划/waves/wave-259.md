# Wave 259: P0 Strict Annotation-Free Lifecycle Model — `skip_demand` Pre-Check Optimization + Full `zx_weaken` Retirement + Tier 2 Fixpoint & `stage0` Promotion

- **Date**: 2026-12-10
- **Previous Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **New Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w259-stage3/bin/zxc-bootstrap` (`w259-stage3`, **`10.75 MB`**, SHA-256 `e134f1d689d614c8c1d7d58fc7d5fbd322a4b71300837331ce87f414c91508d9`, 4-stage clean `stage2 == stage3 == stage4` fixpoint verified)
- **Wave Type**: Tier 2 milestone fixpoint + `stage0` promotion wave (`PROD_ZIG +86/-51 NET=+35`, `MAX_SINGLE=+19 <= 50`, `SEED_NET=+0`, `unref=0`, `AUDIT=PASS`)

## 1. Changes Implemented

1. **Conflict-Audit `skip_demand` Optimization (`infer` `-1.82s`, `wall` `10.85s -> 8.95s`, `max_rss` `249 MB -> 239 MB`)**:
    - Reverted an initial `shared_memo` cross-pass experiment after clean profiling showed `Summaries.Storage.prepare` misses pre-inline `settled`/`demanded`/`planned` memo keys while spiking peak RSS to `364 MB`.
    - `packages/genz/src/zx/uniqueness/root.zig`, `packages/genz/src/zx/uniqueness/program/driver.zig`, `packages/genz/src/zx/function_analysis.zig`, `packages/genz/src/zx/render.zig`: Added `skip_demand` (`createAuditConcurrent` / `analyzeConcurrentSkipDemand`), returning empty `.Demand` feedbacks in `.VisitBatch` so pre-inline `auditOwnership` skips growth-copy demand and round-2 `.Settle` (`-1.78s` pure infer savings, `0` extra `Memo` RAM).
2. **Sound Retirement of `zx_weaken` & Implicit COW (`371` call sites / `117` files -> `0`)**:
    - `packages/genz/src/analysis/uniqueness/function/plan/update_flags.zx`: Required `in.target.unique` for `CollectionKind.Push` and `CollectionKind.Concat` (`frontier_flag` / `lazy_flag`), guaranteeing shared/aliased targets never mutate buffers in place even outside `verified_compile`.
    - `packages/genz/src/analysis/state/ownership/needed.zx`: Returned `false` so ownership projection never triggers weakening.
    - `packages/genz/src/analysis/state/ownership/projection/execute.rx`: Short-circuited directly to `publish_ast([$in.writer, $in.value, null])` so zero `zx_weaken_*` helpers or `.cap = 0` statements are emitted.
    - `packages/genz/src/analysis/collections/update/buffer.zx`: Restricted `transfer` to `(in.in_place || fresh) && in.represented && transfer`, closing runtime `.cap != 0` COW fallback on non-unique `ListUpdate`.
    - `packages/genz/src/analysis/string_append/analyze_loop.zx`: Copied `cand_init` (`used: copy(cand_init)`) so `used` and `disqualified` no longer alias.
    - `packages/genz/src/analysis/uniqueness/function/levels/finish.zx`: Updated `Operation.Push` base output uniqueness to `unique: true` (sound with `update_flags.zx` requiring `in.target.unique` and still gated by `linear` usage), preserving exclusive loop fusion (`s4a2b_loop_string_copy_test`).
    - `packages/test/tests/ownership/returns_test.zig`: Added runtime soundness + zero-`zx_weaken_` tests for aliased struct returns (`makePair`) and shared `push`/`concat` callees (`4123`), plus direct local alias `.ownership` rejection (`compileProjectVerified`). Tracked non-unique `ExpressionKind.Call` return & same-aggregate `{ a: x, b: x }` `qualify.zx` tightening for the next slice.

## 2. Tier 2 Multi-Stage Fixpoint, Benchmarks & Regressions

- **4-Stage Clean Tier 2 Fixpoint (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, isolated `ZIG_GLOBAL_CACHE_DIR` & `--cache-dir` per stage)**:
    - `w259-stage1` (`w235-stage2`): `783b9625aa989bf46f764724bcf721ea728c0fccf9086eff38595af436e8070e`
    - `w259-stage2` (`w259-stage1`): `e134f1d689d614c8c1d7d58fc7d5fbd322a4b71300837331ce87f414c91508d9`
    - `w259-stage3` (`w259-stage2`): `e134f1d689d614c8c1d7d58fc7d5fbd322a4b71300837331ce87f414c91508d9`
    - `w259-stage4` (`w259-stage3`): **`e134f1d689d614c8c1d7d58fc7d5fbd322a4b71300837331ce87f414c91508d9`** (`stage2 == stage3 == stage4` exact SHA-256 match)
- **5-Manifest Byte Parity & Zero-`zx_weaken_` Verification (`w259-stage3 == w259-stage4`)**:
    - `compiler/main.json` (`4,111` files), `compiler/execution.json` (`3,976` files), `compiler/host.json` (`292` files), `compiler/io.json` (`280` files), `cli/main.json` (`4,111` files): **ALL 5 byte-for-byte identical (`PARITY=PASS`), `zx_weaken_ = 0`, `[ownership-audit] total=0`**.
- **3x Cold `main.json` (`smoke_stage1.py`, `w259-stage3`)**:
    - Run 1: `wall=8.96s, max_rss=239MB, bin=10.75MB` (`infer 4418ms, emit 3719ms, write 269ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=8.95s, max_rss=239MB, bin=10.75MB` (`infer 4437ms, emit 3724ms, write 262ms`), `STAGE1_SMOKE=PASS`
    - Run 3: `wall=8.96s, max_rss=239MB, bin=10.75MB` (`infer 4448ms, emit 3716ms, write 271ms`), `STAGE1_SMOKE=PASS`
- **End-to-End `zray -> bin` Cold Metrics**:
    - Clean cold `w259-stage4` `zig build bootstrap-stage` (`ReleaseSmall`, `-Dgenerated-partitions=4`): **`99.39s real / 1,021,788,160 B (~974.5 MiB) max_rss`**.
    - Clean cold `calc.zx` + `helper.zx` (`zxc build calc.zx --out calc --mode app --optimize small --no-cache`, clean `ZIG_GLOBAL_CACHE_DIR`): **`1.54s real / 326,090,752 B (~311.0 MiB) max_rss / 166,248 B`**.
- **Full Targeted Regression Matrix (`-Dstage0=w259-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `test-ownership-contracts` (**`132/132`** passed), `test-loop-string-copy` (passed), `test-map-set` (passed), `test-rx-state-app` (**`8/8`** passed) -> `exit 0`
    - `packages/compiler`: `test-rx test` -> **`380/380` (`39 + 320 + 21`) passed (`exit 0`)**
    - `packages/cli`: `test test-stores` -> **`35/35` (`4 + 31`) passed (`exit 0`)**
    - `packages/pkgs`: `zig build` -> `exit 0`
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`MAX_SINGLE=+19 <= 50`, `SEED_NET=+0`, `unref=0`)
