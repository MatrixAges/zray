# Wave 352: `docs/zx_generators_plan.md` §9 & §10 — G1 `Seq<T>` / `yield` Pilot & Expansion Migration + Docs Sync

- **Date**: 2026-12-12
- **Reused Stage0 Generator**: `.zig-cache/verification-tmp/w350-stage3/bin/zxc-bootstrap` (`12.19 MB` / `12,783,312 B`, SHA-256 `211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57`)
- **Wave Type**: Self-hosted G1 generator migration & norm documentation sync (`PROD_ZIG +0/-0 NET=0`, `MAX_SINGLE=+0`, `SEED_NET=+0`, `op_switch=+0`, `unref=0`).

## 1. Pilot & Expansion Migrations

1. **Pilot 1 (`packages/compiler/src/zx/modules/semantic_cache/binary/encode.zx`)**:
    - Replaced the intermediate `sections: u8[][]` loop with private generator `encodeSections` (`Seq<u8[]>`) + `appendSection` via `.reduce(...)`.
    - Verified standalone pilot first: `compiler bootstrap-stage`, `smoke_stage1.py` (`11.67s / 265MB / 12.22MB`, `STAGE1_SMOKE=PASS`), `test-semantic-cache`, and `test-persistent-cache` (`5/5`).
2. **Expansion (`emit_origins.zx`, `owners.zx`, `inspect.zx`)**:
    - **`packages/compiler/src/zx/modules/artifact/type_builder/emit_origins.zx`**: extracted private generator `typeOrder(): Seq<u32>` + `appendOrigins` via `.reduce(...)`, eliminating all three intermediate `u32[]` arrays (`order`, `order_ext`, `full_order`).
    - **`packages/compiler/src/backends/zig/partition/layout/owners.zx`**: extracted private generator `dfsOrder(): Seq<u32>` + `assignOwner` via `.reduce(...)`, eliminating the `order: u32[]` DFS buffer; smoke RSS stayed at `265MB` (`STAGE1_SMOKE=PASS`).
    - **`packages/lint/src/semantic/pipeline/nested/inspect.zx`**: extracted private generator `orderedStages(): Seq<StepInfo>` + `renderStage` via `.reduce(...)`, eliminating the intermediate `ordered: StepInfo[]` list.
    - Kept `packages/compiler/src/zx/modules/semantic_cache/fingerprint/compiled_context.zx` unchanged per `docs/zx_generators_plan.md` §2.1 (insertion sort requires comparing prior elements).
3. **Norms & Skills Sync (`docs/zx_generators_plan.md` §10)**:
    - Synced [rules/代码规范.md](file:///Users/xwd/Documents/MatrixAges/zxc/rules/代码规范.md) and [packages/skills/rx/编码约定.md](file:///Users/xwd/Documents/MatrixAges/zxc/packages/skills/rx/编码约定.md) with G1 `function (...): Seq<T>` / `yield` / `yield ...expr` usage, 4 target scenarios, non-applicable boundaries, and the 5 enabled `warning[generator]` rules.
    - Updated [docs/zx_generators_plan.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/zx_generators_plan.md) header status and ticked `G1 晋升与迁移 [x]` in [docs/todos_self_hosted.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_self_hosted.md).

## 2. Verification Summary

- **Tier 1 (`verify_tier1.py`, `-Dstage0=w350-stage3`, `-Dgenerated-partitions=4`, `total_elapsed=225.6s`)**: **`TIER1_VERIFY=PASS`** (`8/8` steps):
    - `smoke_stage1.py`: **`wall=11.70s / max_rss=265MB / bin=12.22MB`** (`infer 5013ms, emit 4698ms, write 296ms`, **`STAGE1_SMOKE=PASS`**).
    - `compiler test` (`12.4s`), `pkgs build` (`0.9s`), `cli build` (`99.6s`), `cli test` (`13.7s`), `store_paths_test.ts` (`16/16`), `watch_test.ts` (`1/1`).
- **Curated Regression Suites & Unreferenced Check**:
    - `packages/compiler` `test-rx`, `packages/cli` `test-stores`, `packages/test` (`test-arena`, `test-verification`, `test-expression-bindings`, `test-tagged-union`, `test-cache-codec`, `test-semantic-cache`, `test-persistent-cache`, `test-rx-runtime`, `test-library-link`, `test-generators`, `test-shortcut-lint`, `test-pipeline`): **all passed (`exit 0`)**.
    - `report_unreferenced.py --fail-on-findings`: **`manifests=7 files=0 exports=0 reachable=12040/12095`**.
- **6-Package Regular `zxc lint` After Migration (`LINT_EXIT=0`)**:
    - Total `warning[generator]:` findings dropped **`4 -> 1`** (leaving only intentional insertion sort in `compiled_context.zx:34`). Zero warnings on `encode.zx`, `emit_origins.zx`, `owners.zx`, and `inspect.zx`, and `0` G2 noise.
