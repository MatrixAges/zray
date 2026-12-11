# Wave 299: `H1` Part 2 + `G2` Closure (`docs/zx_low_hanging_cleanup_plan.md` 100% Complete)

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap` (`11.33 MB` / `11,880,416 B`, SHA-256 `70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`)
- **Wave Type**: Low-hanging cleanup Final Closure (`H1` Part 2 + `G2` Hot Endianness Readers; `PROD_ZIG NET=-188`, `SEED_NET=0`, `unref=0`, `unref_repo=0f/0e`)

## 1. `H1` Part 2 — Identity Package Registration Removal (`-187` Prod Zig + `-51` JSON Entries)

1. **Identity Pruning**:
    - [source_packages.zig](../../../packages/compiler/build/source_packages.zig): stripped all `187` identity entries (`198 -> 11`), retaining only the `11` non-identity alias exceptions (`genz/reference_{imports,mark,model,roots}`, `genz/name_constants`, `genz/partition_groups`, `genz/abi/model`, `compiler/error_effects`, `core/error_effects/functions`, `compiler/type_name`, `lint/naming`).
    - [packages/cli/build/source.json](../../../packages/cli/build/source.json): stripped all `40` identity entries (`43 -> 3`), retaining only `genz/abi/model`, `cli/native_module_lookup`, and `workspace/ignored`.
    - [packages/pkgs/build/source.json](../../../packages/pkgs/build/source.json): emptied `"packages": []` (`11 -> 0` identity entries).
2. **6-Manifest Zero-Diff Proof (`w298-stage3`, `diff -rq -x .zxc-inputs` before vs after `H1`)**:
    - `H1_ZERO_DIFF_main=PASS`, `H1_ZERO_DIFF_execution=PASS`, `H1_ZERO_DIFF_io=PASS`, `H1_ZERO_DIFF_host=PASS`, `H1_ZERO_DIFF_cli=PASS`, `H1_ZERO_DIFF_pkgs=PASS` (`0` diffs across all `6` manifests).

## 2. `G2` Closure — 6 Hot Readers Migrated to `bytes.readU{16,32,64}Native`

1. **Migrated Readers (`0` remaining `os.endianness()` hits repo-wide)**:
    - [column_view/list/u32.zx](../../../packages/core/src/column_view/list/u32.zx): `bytes.readU32(..., os.endianness() == "LE")` -> `bytes.readU32Native(...)` (dropped `std:os`).
    - [column_view/u16.zx](../../../packages/core/src/column_view/u16.zx): byte shift + `os.endianness() == "LE"` -> `bytes.readU16Native(...)` (dropped `std:integer` & `std:os`).
    - [column_view/u32.zx](../../../packages/core/src/column_view/u32.zx): `bytes.readU32(..., os.endianness() == "LE")` -> `bytes.readU32Native(...)` (dropped `std:os`).
    - [column_view/u64.zx](../../../packages/core/src/column_view/u64.zx): `read_u64` + `os.endianness() == "LE"` -> `bytes.readU64Native(...)` (dropped `std:os` & `bytes/read_u64`; also removed `"bytes/read_u64.zx"` copy from [packages/cli/build/source.zig](../../../packages/cli/build/source.zig)).
    - [constant/payload_word.zx](../../../packages/core/src/constant/payload_word.zx) & [ast/rows/read_position.zx](../../../packages/genz/src/ast/rows/read_position.zx): `readU32` + `readU64` + `os.endianness() == "LE"` -> `bytes.readU32Native` / `bytes.readU64Native` (dropped `std:os` & `core/bytes/read_u64`).
2. **Closed 100% of `docs/zx_low_hanging_cleanup_plan.md`**:
    - Marked `[x]` on `G2`, `H1`, and synced `F2`, `F3`, `G1`, `H5` in [docs/zx_low_hanging_cleanup_plan.md](../../zx_low_hanging_cleanup_plan.md) and [docs/todos_self_hosted.md](../../todos_self_hosted.md).

## 3. Verification

- **`w299-stage1` Build & `smoke_stage1.py` (`-Dstage0=w298-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=10.49s, max_rss=253MB, bin=11.33MB`** (`infer=5003ms, emit=4226ms, write=272ms`, `9,858` modules, **`STAGE1_SMOKE=PASS`**).
- **7-Manifest Unreferenced Hard Gate (`report_unreferenced.py --bin w299-stage1 --fail-on-findings`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12459/12514`** (`exit 0`).
- **Regression Suites & Repo Gates**:
    - `packages/cli` (`test`, `test-stores`, `install`, `store_paths_test.ts` `16/16`, `watch_test.ts` `1/1`), `packages/pkgs` (`zig build`), `packages/compiler` (`test-rx`, `test`): **`exit 0`**.
    - `packages/test` 12 suites (`test-zx-import-paths`, `test-rx-inference`, `test-module-graphs`, `test-ownership-contracts`, `test-rx-state-app`, `test-rx-union-switch`, `test-verification`, `test-hardware-resources`, `test-bytes-index`, `test-u64-map`, `test-types-sharding`, `test-arena` [`ReleaseSafe`]): **`12/12` passed (`exit 0`)**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - Live hard gates: `scripts/check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json <final.json>` (`REPO_RULES=PASS`) and `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json <final.json>` (`AUDIT=PASS`, `PROD_ZIG NET=-188`, `unref_repo=0f/0e`).
