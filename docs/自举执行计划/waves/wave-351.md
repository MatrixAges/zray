# Wave 351: `docs/zx_generators_plan.md` §8 & §9 — G1 Post-Promotion Semantic Lint (`warning[generator]`) & G2 Gating

- **Date**: 2026-12-12
- **Reused Stage0 Generator**: `.zig-cache/verification-tmp/w350-stage3/bin/zxc-bootstrap` (`12.19 MB` / `12,783,312 B`, SHA-256 `211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57`)
- **Wave Type**: Language semantic lint feature wave (`PROD_ZIG +73 -1 NET=+72`, `MAX_SINGLE=+30`, `SEED_NET=+0`, `op_switch=+0`, `unref=0`).

## 1. Implementation Summary

1. **G2 Gating on IR Candidate Collector (`packages/lint/src/semantic/generator/`)**:
    - Added `include_g2: bool` to `model.zx`, gated `cursor_step` and `incremental_machine` in `collect.zx` behind `in.include_g2`, and emitted `[prefer-generator-single-pass]` (regular lint mode) vs `[G1 single-pass-list]` (G0 census mode) in `single_pass.zx`.
    - Retained `lint.source.collectGeneratorCandidates` (`include_g2 = true` for `ZXC_REPORT_GENERATOR_CANDIDATES` G0 census) and added `collectG1GeneratorCandidates` (`include_g2 = false`) and `collectGeneratorSourceHints` in `packages/lint/src/source.zig`.
2. **All 5 G1 Source-Level Rules (`packages/lint/src/semantic/generator/source/`)**:
    - Wired `Op.LintGeneratorSource` / `lint_generator_source` through `packages/lint/src/facade/{model.zx,facade.rx}` to `packages/lint/src/semantic/generator/source/entry.rx` -> `collect.zx`:
        - `prefer-generator-single-pass` & `prefer-yield-spread` nested-push (`single_pass_and_spread.zx`, `single_pass_check.zx`, `seq_loop_pair.zx`, `loop_push.zx`)
        - `prefer-generator-producer` (`producer.zx`, `producer_build.zx`)
        - `prefer-yield-spread` collected-loop & `generator-trivial-passthrough` (`gen_bodies.zx`, `spread_collect.zx`, `yield_index_loop.zx`)
        - `generator-unnecessary-collect` (`unnecessary_collect.zx`)
    - Verified `zxc fmt --write` & `zxc lint --max-lines 240` pass with `0` errors across all `.zx`/`.rx` files in `packages/lint/src/semantic/generator` and `packages/lint/src/facade`.
3. **Non-Blocking `warning[generator]:` CLI Integration (`packages/cli/src/cli/`)**:
    - Added `reportGeneratorFile` & `reportGeneratorTable` (span-deduplicated `warning[generator]: path:line:col: [rule] ...`) in `shortcuts.zig`, wired into `lint/source.zig` (`context.options.linting`) and `loop_copy.zig` (`emit_shortcuts or fail_shortcuts`) without turning non-blocking advice into exit-code failure.

## 2. Verification & 6-Package Signal Audit

- **Generator Tests (`packages/test` `test-generators`)**: **`27/27` passed** (`0` leaks) — all `21` existing G0/G1 tests plus `6` new positive & negative test suites in [lint_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/generators/lint_test.zig) covering every G1 rule and confirming G2 patterns emit `0` warnings under both source and IR G1 paths.
- **Tier 1 (`verify_tier1.py`, `-Dstage0=w350-stage3`, `-Dgenerated-partitions=4`, `total_elapsed=236.8s`)**: **`TIER1_VERIFY=PASS`** (`8/8` steps):
    - `smoke_stage1.py`: **`wall=10.97s / max_rss=266MB / bin=12.22MB`** (`infer 4964ms, emit 4707ms, write 277ms`, **`STAGE1_SMOKE=PASS`**).
    - `compiler test` (`12.8s`), `pkgs build` (`3.0s`), `cli build` (`102.4s`), `cli test` (`13.8s`), `store_paths_test.ts` (`16/16`), `watch_test.ts` (`1/1`).
- **Curated Suites & Unreferenced Proof**:
    - `packages/compiler` `test-rx`, `packages/cli` `test-stores`, `packages/test` (`test-arena`, `test-verification`, `test-expression-bindings`, `test-tagged-union`, `test-cache-codec`, `test-semantic-cache`, `test-persistent-cache`, `test-rx-runtime`, `test-library-link`, `test-generators`, `test-shortcut-lint`): **all passed**.
    - `report_unreferenced.py --fail-on-findings`: **`manifests=7 files=0 exports=0 reachable=12040/12095`**.
- **6-Package Regular `zxc lint` Signal Audit (`core`/`compiler`/`genz`/`lint`/`cli`/`std`, `LINT_EXIT=0`, `0` G2 warnings, **`4`** total G1 hits)**:
    - `3` `[prefer-generator-single-pass]` + `1` `[prefer-yield-spread]`:
        1. `packages/compiler/src/backends/zig/partition/layout/owners.zx:69:11` (`[prefer-generator-single-pass]`, post-order DFS `order` list)
        2. `packages/compiler/src/zx/modules/artifact/type_builder/emit_origins.zx:50:11` (`[prefer-generator-single-pass]`, single-pass `full_order` builder)
        3. `packages/compiler/src/zx/modules/semantic_cache/binary/encode.zx:66:11` (`[prefer-generator-single-pass]`, single-pass `sections` encoder)
        4. `packages/compiler/src/zx/modules/semantic_cache/fingerprint/compiled_context.zx:34:11` (`[prefer-yield-spread]`, nested insertion-sort loop `sorted`)
    - **Recommended Next Pilot Directories**: `packages/compiler/src/zx/modules/semantic_cache/` and `packages/compiler/src/zx/modules/artifact/type_builder/` (`owners.zx` can also be piloted independently alongside `emit_origins.zx` / `encode.zx`, while `compiled_context.zx` keeps its insertion-sort comparison untouched per boundary rules).
- **Repo Rules & Wave Audit**: `test_repo_rules.py` (`26/26 OK`), `REPO_RULES=PASS`, `AUDIT=PASS` (`PROD_ZIG +73 -1 NET=+72`, `op_switch=+0`).
