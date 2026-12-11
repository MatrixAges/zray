# Wave 287: Low-Hanging Cleanup Wave 2 Batch 1 — Built-in `Map` Replacement Across `compiler/rx`

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Low-hanging cleanup Wave 2 `F1` Batch 1 (`compiler/rx`; `PROD_ZIG +0/-0 NET=+0`, `MAX_SINGLE=+0`, `SEED_NET=0`, `unref=0`)

## 1. Replaced `compiler/rx` Module-Private Tables (`3` Tables, `3` Deleted Files)

- **`compiler/src/rx/analysis/gateway/routes/`**:
    - Replaced both `core/bytes/index` hash tables (`names` & `catalog` `Index`) in [conflicts.zx](../../../packages/compiler/src/rx/analysis/gateway/routes/conflicts.zx) (`112 -> 101` lines) with `Map<string, u32>`, preserving route conflict bitmask merging and service-route indexing.
- **`compiler/src/rx/analysis/inference/unification/fields/`**:
    - Replaced open-addressing `u64[]` bucket probing with `Map<string, u64>` across [model.zx](../../../packages/compiler/src/rx/analysis/inference/unification/fields/model.zx) (`indexed: bool`), [capacity.zx](../../../packages/compiler/src/rx/analysis/inference/unification/fields/capacity.zx), [register.zx](../../../packages/compiler/src/rx/analysis/inference/unification/fields/register.zx), and [positions.zx](../../../packages/compiler/src/rx/analysis/inference/unification/fields/positions.zx) (preserving linear-scan fast-path when below thresholds).
    - Physically deleted (`git rm`) `probe.zx` (`41` lines).
- **`compiler/src/rx/schema/keys/`**:
    - Replaced `text`/`buckets`/`capacity` open-addressing arrays with `primary: Map<string, u64>` and `secondary: Map<string, u64>` across [model.zx](../../../packages/compiler/src/rx/schema/keys/model.zx), [empty.zx](../../../packages/compiler/src/rx/schema/keys/empty.zx), and [claim.zx](../../../packages/compiler/src/rx/schema/keys/claim.zx) (keeping the 1-key fast path and external `Input`/`Output` contract intact so all `6` callers require zero edits).
    - Physically deleted (`git rm`) `const.zx` and `reserve.zx` (`60` lines).
- **Deliberate Preservation Recorded in [docs/zx_low_hanging_cleanup_plan.md](../../zx_low_hanging_cleanup_plan.md)**:
    - Preserved `rx/analysis/project/source_graph/construct/probe.zx` because [source_graph.zig](../../../packages/compiler/src/rx/analysis/project/source_graph.zig) directly `@memcpy`s `setup.buckets` into the shared Zig/ZX `project.source_index.Map` ABI.

## 2. Build, A/B Smoke & Verification

- **`w287-stage1` Build & A/B `scripts/smoke_stage1.py` (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - Baseline `w280-stage3`: **`wall=10.08s, max_rss=251MB, bin=11.27MB`** (`STAGE1_SMOKE=PASS`).
    - Current `w287-stage1`: **`wall=10.73s, max_rss=256MB, bin=11.28MB`** (`STAGE1_SMOKE=PASS`, `-0.07s` vs Wave 286 `10.80s`).
- **`ZXC_CHECK_OWNERSHIP=1` (`w287-stage1`)**: **`[ownership-audit] total=0`** across `main`, `execution`, `io`, `host`, and `cli`.
- **Regression Matrix & Formatting**:
    - `packages/test` (`test-rx-inference`, `test-rx-state-app`, `test-rx-union-switch`, `test-rx-attribute-runtime`, `test-module-graphs`, `test-ownership-contracts`): **`exit 0`** (including `6` RX attribute rejections, `55` RX attribute executions, `8` RX native Store tests).
    - `packages/compiler` (`test-rx`, `test`) and `packages/cli` (`test`, `test-stores`): **`exit 0`**.
    - `zxc fmt --check` & `zxc lint` across all `8` modified `.zx` files (`320` total lines, max `101` lines): **`0` errors**.
