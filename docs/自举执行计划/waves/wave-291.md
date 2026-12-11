# Wave 291: `H3` Part 1 — Dedicated `error.InternalOverflow` Propagation (`genz`, `compiler/backends`, `verified_compile`, `cli`, `test/support`), CLI Diagnostic & Diff Guardrail

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Low-hanging cleanup Wave 3 (`docs/zx_low_hanging_cleanup_plan.md` `H3` Part 1; `SEED_NET=0`, `unref=0`)

## 1. Overflow Error Propagation & Scope Cleared (`44` Mappings Across `22` Zig Files; Repo `142 -> 98`)

1. **`packages/genz` (`12` H3 files / `18` mappings + explicit caller error sets)**:
    - Replaced `error.Overflow` / `error.IntegerOverflow => [return] error.OutOfMemory` with `error.InternalOverflow` across [blocks.zig](../../../packages/genz/src/node/blocks.zig), [import_payloads.zig](../../../packages/genz/src/node/import_payloads.zig), [render.zig](../../../packages/genz/src/render.zig), [publication.zig](../../../packages/genz/src/zx/construction/publication.zig), [modules.zig](../../../packages/genz/src/zx/modules.zig), [types.zig](../../../packages/genz/src/zx/types.zig), [function.zig](../../../packages/genz/src/zx/uniqueness/function.zig), [bodies.zig](../../../packages/genz/src/zx/uniqueness/program/bodies.zig), [driver.zig](../../../packages/genz/src/zx/uniqueness/program/driver.zig), [visits.zig](../../../packages/genz/src/zx/uniqueness/program/visits.zig), [slots.zig](../../../packages/genz/src/zx/uniqueness/slots.zig), and [trace.zig](../../../packages/genz/src/zx/uniqueness/trace.zig) (preserving `uniqueness/memo.zig:171` corrupt disk-cache discard).
    - Widened explicit `Error` / `std.mem.Allocator.Error` signatures across `host/root.zig`, `zx/lower.zig`, `zx/render.zig` (including `InlineJob.failed` atomic `u8` preserving `InternalOverflow` vs `OutOfMemory`), `zx/function_analysis.zig`, `zx/function_analysis/generated.zig`, `zx/auxiliary.zig`, `zx/members.zig`, `zx/names.zig`, `zx/references.zig`, and `zx/uniqueness/{root,basis,summaries}.zig`.
    - Added `publication.onlyOom(...)` on the `5` `.d.zx` execution callbacks (`publishAstRows`, `readAstProjectionRows`, `readAstAddressRows` in `publication.zig`, `convertStateValue` in `conversion.zig`, `materializeType` in `types.zig`) so both partitioned C-ABI hooks (`execution_host.zig`) and unpartitioned `resolveNative` paths match generated `error{ OutOfMemory, }!T` signatures while panicking explicitly on `InternalOverflow` (`internal integer overflow (compiler bug) in execution hook ...`) instead of masking overflow as `OutOfMemory`.
2. **`packages/compiler/src/backends/` (`5` files / `21` mappings) + `verified_compile.zig` (`1` mapping) + `root.zig`**:
    - Updated [hardware/root.zig](../../../packages/compiler/src/backends/hardware/root.zig) (`2`), [zig/cache.zig](../../../packages/compiler/src/backends/zig/cache.zig) (`2`), [zig/library.zig](../../../packages/compiler/src/backends/zig/library.zig) (`9`), [zig/modules.zig](../../../packages/compiler/src/backends/zig/modules.zig) (`7`), [zig/output.zig](../../../packages/compiler/src/backends/zig/output.zig) (`1`), and [verified_compile.zig](../../../packages/compiler/src/verified_compile.zig) (`1`), plus explicit `.contract` diagnostics for `error.InternalOverflow` in [compiler/src/root.zig](../../../packages/compiler/src/root.zig).
3. **`packages/cli/` (`3` mappings + pass-through guards + top-level diagnostic) & `packages/test/tests/support/lexer.zig` (`1` mapping)**:
    - Updated [native.zig](../../../packages/cli/src/cli/build/native.zig), [analyze.zig](../../../packages/cli/src/cli/library/analyze.zig), [project.zig](../../../packages/cli/src/cli/project.zig), and [lexer.zig](../../../packages/test/tests/support/lexer.zig), plus fatal-error pass-through guards in `cli/compilation/{emit,state}.zig`, `cli/lint/semantic.zig`, `cli/rx/{collection,compile,load}.zig`, `cli/sources.zig`, and `cli/watch.zig`.
    - Updated [main.zig](../../../packages/cli/src/main.zig) to report `error.InternalOverflow` via `reportInternalOverflow(stderr, phase)` (`error: internal integer overflow (compiler bug) during <phase>`) and exit with status `1` across compilation, `check-rx`, and package commands.
4. **Repository Guardrail & Unit Test**:
    - Added `OVERFLOW_TO_OOM_RE` and `check_overflow_to_oom_diff` in [check_repo_rules.py](../../../scripts/check_repo_rules.py) (enforced on diffs and untracked non-test `.zig` files) and added `test_overflow_to_oom_mapping_rejected` in [test_repo_rules.py](../../../scripts/test_repo_rules.py).

## 2. Verification

- **`w291-stage1` Build & `smoke_stage1.py` (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=10.54s, max_rss=253MB, bin=11.30MB`** (`infer=4962ms, emit=4209ms, write=282ms`, **`STAGE1_SMOKE=PASS`**).
- **Regression Suites & Repo Gates**:
    - `python3 scripts/test_repo_rules.py`: **`Ran 20 tests ... OK`**.
    - `packages/compiler` (`test-rx`, `test`): **`exit 0`**.
    - `packages/cli` (`test`, `test-stores`, `zig build`): **`exit 0`**.
    - `packages/pkgs` (`zig build`): **`exit 0`**.
    - `packages/test` (`test-verification` `74/74` enum + `31` Verification CLI + `8/8` public, `test-ownership-contracts`, `test-hardware-resources`, `test-rx-inference`, `test-module-graphs`): **`exit 0`**.
    - Remaining `H3` sites across `compiler/src/{rx,zx,library,verification}` (`98` lines across `60` files) queued directly for Wave 292 (`H3` Part 2).
