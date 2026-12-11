# Wave 288: Low-Hanging Cleanup Wave 2 Batch 2 — Built-in `Set` Replacement (`compiler/zx/modules/project/exports` & `genz/references`) & Persistent-ABI Table Audit

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Low-hanging cleanup Wave 2 `F1` Batch 2 (`compiler/zx/modules/project/exports` + `genz/references`; `PROD_ZIG +0/-0 NET=+0`, `MAX_SINGLE=+0`, `SEED_NET=0`, `unref=0`)

## 1. Replaced Remaining Non-Hot-Path Tables (`2` Tables, `1` Deleted File)

- **`packages/compiler/src/zx/modules/project/exports/`**:
    - Replaced `capacityFor` + `buckets` linear-probing table in [names.zx](../../../packages/compiler/src/zx/modules/project/exports/names.zx) (`79 -> 55` lines) with `Set<string>`, preserving blank/duplicate checks and `default_member` tracking.
    - Physically deleted (`git rm`) `probe.zx` (`49` lines).
- **`packages/genz/src/analysis/references/`**:
    - Replaced manual `capacityFor`, `buckets_init`, and 2-phase probing loop in [thread.zx](../../../packages/genz/src/analysis/references/thread.zx) (`204 -> 159` lines) with two clean loops backed by `Set<string>` (`names_set`).
- **Deliberate Native-ABI / Composite-Key Preservations Documented in [docs/zx_low_hanging_cleanup_plan.md](../../zx_low_hanging_cleanup_plan.md)**:
    - Audited and recorded why the `9` persistent Zig-ABI / `u8[]` / composite-struct probe modules stay in place (`type_shards/buckets.zx`, `function_sources/updates/find_cache_row.zx`, `store_initializers/index_slots/probe.zx`, `compiled/validation/exports/index_slot.zx`, `compiled/initializer_registry/probe.zx`, `project/load/imports/claim.zx`, `source_index/probe.zx`, `verification/call_cache/slot.zx`, `verification/graph/probe_slot.zx`), leaving only the `5` isolated hot-path tables (`semantic/types/index`, `uniqueness/function/updates/pending`, `uniqueness/memo/table`, `uniqueness/sites`) for dedicated perf evaluation.

## 2. Build, A/B Smoke & Verification

- **`w288-stage1` Build & A/B `scripts/smoke_stage1.py` (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - Baseline `w280-stage3`: **`wall=10.06s, max_rss=252MB, bin=11.27MB`** (`STAGE1_SMOKE=PASS`).
    - Current `w288-stage1`: **`wall=11.97s, max_rss=256MB, bin=11.28MB`** (`STAGE1_SMOKE=PASS`; internal `bootstrap`: `infer=5322ms, emit=4615ms, write=278ms` vs `w287` `5295ms/4561ms/280ms`).
- **`ZXC_CHECK_OWNERSHIP=1` (`w288-stage1`)**: **`[ownership-audit] total=0`** across `main`, `execution`, `io`, `host`, and `cli`.
- **Regression Matrix & Formatting**:
    - `packages/test` (`test-zx-import-paths` `14/14`, `test-module-graphs`, `test-ownership-contracts`, `test-verification` `74/74` enum + `8/8` public + `31` CLI): **`exit 0`**.
    - `packages/compiler` (`test-rx`, `test`) and `packages/cli` (`test`, `test-stores`): **`exit 0`**.
    - `zxc fmt --check` & `zxc lint` across `names.zx` (`55` lines) & `thread.zx` (`159` lines): **`0` errors**.
