# Wave 289: Pure Performance Wave — Eliminate `transfer/qualify.zx` Loop-Body Re-Walks & Convergent Conditional Re-Traversals

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Pure compiler performance wave (`PROD_ZIG +0/-0 NET=+0`, `MAX_SINGLE=+0`, `SEED_NET=0`, `unref=0`)

## 1. Root Cause & Optimization Design

- Following Wave 285's loop-state transfer soundness fix, `w287`/`w288-stage1` carried `+0.65s–0.80s` (`~10.08s -> 10.73s–11.97s`) overhead because:
    1. Every reference to `Definition.Carried` or `ExpressionKind.Iteration` repeated `repetitionTargets` (`usage(cond_sym)`) and recursively re-walked `rep.body` with `check_body: false` (bypassing `cachedTransfer`).
    2. Nested `Conditional` / `Binary(Coalesce)` nodes whose two arms peel to the exact same `(node, slot)` or same `(symbol, slot, repeated)` reference re-evaluated both subtrees exponentially.
- **Changes in `packages/genz/src/analysis/uniqueness/function/transfer/`**:
    - Added [peel_target.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/peel_target.zx) (`131` lines): peels up to `8` single-target wrappers (`Field`/`TupleField`/`Scope`/`Object`/`Tuple`) with zero heap allocation so [qualify.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx) evaluates convergent conditional/coalesce arms once.
    - Added [precompute_bodies.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/precompute_bodies.zx) (`104` lines): precomputes each `(owner, slot)` repetition's condition-read safety and `qualify(rep.body, check_body: false)` eligibility once into `rep_body_ok: u64[]` (zero allocations on loop-free functions).
    - Updated [build.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/build.zx) (`212` lines), [repetition_targets.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/repetition_targets.zx) (`107` lines), [reference_step.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/reference_step.zx) (`164` lines), [empty_walk.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/empty_walk.zx) (`239` lines), and [qualify.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx) (`239` lines) to reuse `rep_body_ok` via `O(1)` bit lookups and skip redundant condition/body re-walks.

## 2. A/B Benchmark & Regression Verification

- **Back-to-Back Standalone A/B `scripts/smoke_stage1.py` (`main.json`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - Baseline `w280-stage3`: **`wall=10.11s, max_rss=251MB, bin=11.27MB`** (`infer=4956ms, emit=4219ms, write=285ms`, `STAGE1_SMOKE=PASS`).
    - Pre-optimization `w288-stage1`: `wall=11.97s, max_rss=256MB, bin=11.28MB` (`infer=5322ms, emit=4615ms, write=278ms`).
    - **`w289-stage1` Run 1**: `wall=11.31s, max_rss=253MB, bin=11.30MB` (`infer=5028ms, emit=4235ms, write=309ms`, `STAGE1_SMOKE=PASS`).
    - **`w289-stage1` Run 2**: **`wall=10.13s, max_rss=254MB, bin=11.30MB`** (`infer=5018ms, emit=4228ms, write=283ms`, **`STAGE1_SMOKE=PASS`**, recovering **`emit`** to `+9ms` and total wall to `+0.02s` vs `w280-stage3`).
- **`ZXC_CHECK_OWNERSHIP=1` (`w289-stage1`)**: **`[ownership-audit] total=0`** across `main`, `execution`, `io`, `host`, and `cli`.
- **Tier 1 Regression Suites & Formatting**:
    - `packages/test` (`test-ownership-contracts`, `test-rx-inference`, `test-module-graphs`, `test-walk`): **`exit 0`**.
    - `packages/compiler` (`test-rx`, `test`) and `packages/cli` (`test`, `test-stores`): **`exit 0`**.
    - `zxc fmt --check` & `zxc lint` across all `7` `.zx` files (`<= 239` lines each): **`0` errors**.
