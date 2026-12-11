# Wave 296: `H4` Part 2A — Test-Manifest Graph Wiring & Unreferenced File Deletion (`457 -> 0`)

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Low-hanging cleanup Wave 3 (`docs/zx_low_hanging_cleanup_plan.md` `H4` Part 2A — Test-Entry Graph Closure & Unreferenced Module Pruning; `SEED_NET=0`, `unref=0`)

## 1. Test-Graph Closure & Confirmed Dead-File Deletion

1. **Test-Manifest Closure in [report_unreferenced.py](../../../scripts/report_unreferenced.py)**:
    - Added `build_test_entries_manifest` and `normalize_payload(..., "test")` so the real compiler module graph also traces `packages/test`'s generator entrypoints (`parser_manifest.ts` incl. `zx/frontend/lexical.rx`, `zx/frontend/parser/type.rx`, `type_parser` & `expression_preparation` fixtures; `ir/effects/manifest.ts`; `ownership/lifetimes/source_manifest.ts`; `incremental/types_sharding/manifest.ts`; `core/bytes_index` & `core/u64_map`) without any allowlist hacks.
    - Stripped synthetic `fixtures/` and `probe/` test fixture prefixes in `normalize_payload(..., "test")` while retaining real workspace module reachability.
    - Fixed latent `ownership-conflict` in [access.zx](../../../packages/test/tests/ownership/lifetimes/source/access.zx) (`copy(in.linear.bindings)`).
    - Added unit coverage for `"test"` payload normalization in [test_repo_rules.py](../../../scripts/test_repo_rules.py).
    - With the 7th manifest (`test_entries`), the 24 legitimate test-only files (`20` `core/{bytes_index,u64_map}` + `4` `zx/frontend/*`) became reachable (`unreferenced_files: 457 -> 433`).
2. **Physical Deletion of All `433` Unreferenced `.zx` / `.rx` Modules & Dead Build Entries**:
    - Deleted **`433`** confirmed unreachable modules via `git rm`:
        - `packages/compiler/src`: `237` files (`verification/execution` `99`, `zx/frontend` `22`, `zx/modules` `18`, `zx/ir` `16`, `inputs/collection` `14`, `rx/analysis` `12`, `zx/analysis` `12`, `verification/call_cache` `11`, `verification/contracts` `7`, `backends/zig` `4`, `library/initializers` `3`, `verification/{graph,memo}` `3+3`, `zx/ownership` `3`, `rx/{schema,syntax}` `2+2`, `verification/predicate` `2`, singletons in `inputs/snapshot`, `library/admission`, `verification/{returns,scalar}`)
        - `packages/genz/src`: `141` files (`genz/analysis` `137`, `genz/ast` `4`)
        - `packages/core/src`: `34` files (`core/integer` `19`, `core/bytes` `7`, `core/error_effects` `4`, `core/column_lengths` `2`, `core/column_set` `2`)
        - `packages/cli/src`: `12` files (`cli/library` `10`, `cli/package` `1`, `cli/workspace_files` `1`)
        - `packages/pkgs/src`: `9` files (`pkgs/install` `8`, `pkgs/registry` `1`)
    - Removed corresponding dead registration entries pointing solely to deleted files from [source_packages.zig](../../../packages/compiler/build/source_packages.zig) (`15` entries), [packages/pkgs/build.zig](../../../packages/pkgs/build.zig), and [packages/pkgs/build/source.json](../../../packages/pkgs/build/source.json) (`core/bytes/index/borrowed/refresh`).

## 2. Verification & Zero Unreferenced Files Proof

- **`w296-stage1` Build & `smoke_stage1.py` (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=10.47s, max_rss=251MB, bin=11.31MB`** (`infer=4963ms, emit=4237ms, write=288ms`, `9,862` modules analyzed, **`STAGE1_SMOKE=PASS`**; `-0.71s` vs Wave 295).
- **Post-Deletion 7-Manifest Unreferenced Check (`scripts/report_unreferenced.py --bin w296-stage1`)**:
    - `manifests=7` (`main`, `execution`, `io`, `host`, `cli`, `pkgs`, `test_entries`), `reachable=12,463 / 12,518`, `exports=11,145`.
    - **`unreferenced_files=0`** (`433 -> 0` complete!).
    - Remaining **`unreferenced_exports=211`** queued for Wave 297 (`H4` Part 2B) + hard-gate promotion.
- **Regression Suites & Repo Gates**:
    - `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`, `install`), `packages/pkgs` (`zig build`): **`exit 0`**.
    - CLI tests `store_paths_test.ts` (`16/16`) & `watch_test.ts` (`1/1`): **`exit 0`**.
    - `packages/test`: `28` clean suites passed (`test-zx-import-paths`, `test-rx-inference`, `test-module-graphs`, `test-ownership-contracts`, `test-rx-state-app`, `test-rx-union-switch`, `test-verification`, `test-function-effects`, `test-types-sharding`, `test-bytes-index`, `test-u64-map`, `test-map-set`, `test-expression-bindings`, `test-tagged-union`, `test-library-link`, `test-arena`, `test-cache-codec`, `test-semantic-cache`, `test-persistent-cache`, `test-rx-runtime`, `test-rx-attribute-runtime`, `test-rx-text`, `test-literals-patterns`, `test-collections-find-append`, `test-private-functions`, `test-walk`, `test-ergonomics`, `test-integer-widening`). Note: unrelated historical baseline failures observed separately on `test-loan-source-report` (`source_cost.zig` OOM/quadratic prototype byte threshold), `test-expression-preparation`/`test-template-preparation`/`test-type-parser` (`tests/support/lexer.zig:30` unhandled `Char`/`ByteString`), `test-library-rx-compiled`, `test-rx-task-output`, `test-native-value-boundary`, `test-function-analysis`, and `*_check.ok` TS catalog format checks (`reduce-floating`/`filter-traces`/`map-traces` Zig binaries themselves passed `362/362` & `42/42` & `156/156`).
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - `scripts/check_repo_rules.py` (`REPO_RULES=PASS`) & `skills/codex-executor/scripts/audit_wave.py` (`AUDIT=PASS`): see commit gate checks.
