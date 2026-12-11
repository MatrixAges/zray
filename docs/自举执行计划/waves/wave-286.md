# Wave 286: Low-Hanging Cleanup Wave 2 Pilot — Built-in `Map`/`Set` Replacement (`hardware/construction/dag` & `pkgs/workspace/edges`)

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Low-hanging cleanup Wave 2 `F1` Pilot (`docs/zx_low_hanging_cleanup_plan.md`; `PROD_ZIG +0/-0 NET=+0`, `MAX_SINGLE=+0`, `SEED_NET=0`, `unref=0`)

## 1. Pilot 1 — `packages/compiler/src/backends/hardware/construction/dag/` (`Map<string, u32>`)

- Replaced manual open-addressing hash fields `keys: string[], ids: u32[], buckets: u32[]` and `empty_slot` constant in [model.zx](../../../packages/compiler/src/backends/hardware/construction/dag/model.zx) with `table: Map<string, u32>`.
- Initialized `empty_table: Map<string, u32> = Map.empty()` in [prepare.zx](../../../packages/compiler/src/backends/hardware/construction/workflow/prepare.zx).
- Migrated all `4` callers ([binary.zx](../../../packages/compiler/src/backends/hardware/construction/dag/binary.zx), [constant.zx](../../../packages/compiler/src/backends/hardware/construction/dag/constant.zx), [select.zx](../../../packages/compiler/src/backends/hardware/construction/dag/select.zx), [unary.zx](../../../packages/compiler/src/backends/hardware/construction/dag/unary.zx)) from `lookup`/`insert` to `builder.table.get(key)` and `builder.table.set(key, id)[0]`.
- Physically deleted (`git rm`) `3` hand-rolled hash files: `dag/hash.zx`, `dag/lookup.zx`, and `dag/insert.zx` (`164` lines removed; `constant.zx` also trimmed from `251 -> 240` lines).

## 2. Pilot 2 — `packages/pkgs/src/workspace/edges/` (`Set<string>`)

- Replaced manual open-addressing duplicate-edge hash table (`buckets: u64[]` + `zeroBuckets` + `insertName`) in [owner.zx](../../../packages/pkgs/src/workspace/edges/owner.zx) with `seen: Set<string>` (`Set.empty()`, `s.seen.has(name)` / `s.seen.add(name)[0]`), preserving single-edge fast-path (`length <= 1`).
- Physically deleted (`git rm`) `2` hand-rolled hash files: `workspace/edges/insert_name.zx` and `workspace/edges/zero_buckets.zx` (`71` lines removed).

## 3. Build, A/B Smoke & Verification

- **`w286-stage1` Build & A/B `scripts/smoke_stage1.py` (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - Baseline `w280-stage3`: **`wall=10.00s, max_rss=252MB, bin=11.27MB`** (`STAGE1_SMOKE=PASS`).
    - Current `w286-stage1`: **`wall=10.80s, max_rss=256MB, bin=11.28MB`** (`STAGE1_SMOKE=PASS`, `+0.80s / +4MB / +0.01MB` vs `w280-stage3`).
- **`ZXC_CHECK_OWNERSHIP=1` (`w286-stage1`)**: **`[ownership-audit] total=0`** across all `6` manifests (`main`, `execution`, `io`, `host`, `cli`, and `pkgs`).
- **Regression Matrix & Formatting**:
    - `packages/test` (`test-hardware-resources`, `test-package-manifest`, `test-map-set`, `test-ownership-contracts`): **`exit 0`**.
    - `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`), `packages/pkgs` (`zig build`): all **`exit 0`**.
    - `zxc fmt --check` & `zxc lint` across all `7` modified `.zx` files (`<= 240` lines each): **`0` errors**.
- Ticked `[x]` on the `F1` pilot completion box in [docs/zx_low_hanging_cleanup_plan.md](../../zx_low_hanging_cleanup_plan.md).
