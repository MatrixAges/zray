# Wave 270: File-Private Pure Functions (`docs/zx_private_helpers_and_walk_plan.md` Part A-1)

- **Date**: 2026-12-11
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with `w270-stage1` (`11.10 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Implemented **Part A-1** of `docs/zx_private_helpers_and_walk_plan.md`:
    - Added optional file-private pure functions `function name(p1: T1, ...): R { ... }` placed after `export default function` in `.zx` executable modules (1–3 explicitly typed positional parameters; zero `core` IR/version bumps and zero `genz` changes; self-hosted compiler sources remain strictly `stage0` compatible).
    - Updated `zx_design_doc.md` (§3.1, §3.3, §14.4, §15), `deepthink_optimization.md`, `docs/zx_private_helpers_and_walk_plan.md` §6, `docs/todos_self_hosted.md`, and `docs/perf_rss_100x_diagnosis.md`.

## 1. Key Changes

1. **Core AST & Frontend Parser (`packages/{core,compiler}/`)**:
    - Added `PrivateParameter`, `PrivateFunction`, and `Program.private_functions` in `packages/core/src/ast.zig`, `zx/frontend/parser/syntax/model.zx`, `syntax/retention/{model,program}.zx`, `syntax/native/{program,inspect}.zx`, `parse.zig`, and `module_result.zig`.
    - Implemented `program/private/{model,token,parse_type,parse_body,parse_params,parse_one,parse}.zx`, `pre_private.zx`, `post_private.zx`, and updated `program/{prefix,function,header/initial,header,local_span,diagnostic}.zx` + `program.rx` (uses `match` attribute for `body`), rejecting `export function`, `async function`, generic `<T>`, `0` or `>=4` params, `{`/`$` params, missing type annotations, `requires`/`ensures` contracts, privates in pure type files, and `declaration_only.zx` barrels.
2. **Lint, Auto-Reordering Format & Non-Fatal Hint (`packages/{lint,compiler,cli}/`)**:
    - Passed `private_functions` directly into `lint/src/syntax/boundaries.zx` (keeping `Body` shape in `lint/src/source.zig` unchanged), updated `spacing/header.zx` & `style/{header,walk}.zx` (rejects `before_default` as `style` error requiring `zxc fmt`, checks `camelCase` helper names, `snake_case` param names, and private body spacing), added `reorder_privates.zx` for idempotent `zxc fmt --write` post-default movement, and exposed `compiler.privateFunctionCount` in `packages/cli/src/cli/lint/source.zig` to emit non-fatal `hint: ... defines <N> private functions (> 6)` to `stderr` with exit code `0`.
3. **Analyzer, DAG Cycle/Unused Checks, Strict Arity, SROA & Entrypoints (`packages/compiler/src/zx/`)**:
    - Implemented 4-pass compilation (`module/privates/{model,resolve_params,resolve,walk_block,walk_call,push_extra,walk_expr,graph,combine,loop_init,prepare_one,fail_one,finish_ownership,append_one}.zx`, `step.rx`, `privates.rx`, and `check_unused.zx`): validates helper/param names, enforces exact positional call arity via `local_tuples` on `FunctionImports`, detects self-cycles, mutual cycles, and default-export back-edges via Kahn topological sort (`"private function call cycle"`), emits `"unused private function"` for unreached helpers, compiles in callee-first topological order with isolated `Local` (`allow_store: false`, unique `"<file>#<name>"` function filenames) and `Statement.constant` + `TupleField(Reference(0), slot)` preludes (SROA-friendly), and runs `ownership/check`.
    - Wired `analysis/publication/{module/*,entry/*}`, `analysis/analyzer/host/root.zig`, and `modules/project/execution/body.zig` (`project.functions` append before `linked_count`, clearing `program.functions`, bypassing semantic cache snapshot records only when privates are present; `rx/analysis/project/history.zig` `bodiesOnly` preserves caller `SemanticCache` reuse).
4. **Tests (`packages/test/`)**:
    - Added `packages/test/tests/language/private_functions_test.zig` (`test-private-functions` in `packages/test/build.zig`) covering 1–3 positional params, DAG order independence, `loop`/`match`/collections/imports/`?.?`/constants/recursive default, non-`pub` Zig emission + empty `public_functions`, RX mixed project execution, `SemanticCache` unaffected-caller reuse, `zxc fmt`/`lint` rules, and all 17 negative diagnostic cases.

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w270-stage1`)**: `wall=9.74s, max_rss=297MB, bin=11.10MB` (`infer 4836ms, emit 4056ms, write 274ms`), `STAGE1_SMOKE=PASS`.
- **Tier 1 Regression Matrix (`-Dstage0=w270-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `zig build test-private-functions test-collections-find-append test-literals-patterns test-rx-union-switch test-rx-inference test-ergonomics test-integer-widening test-ownership-contracts test-loop-string-copy test-map-set test-rx-state-app` -> `exit 0` (`7/7` in `test-private-functions`, `0` failures, `0` leaks, `0` ownership conflicts).
    - `packages/compiler`: `zig build test-rx test` -> `exit 0`.
    - `packages/cli`: `zig build test test-stores` & `zig build` -> `exit 0`.
    - `packages/pkgs`: `zig build` -> `exit 0`.
- **Diff & Rule Audits**:
    - `总 Zig 净删行`: `+70` net production Zig lines (`+75 / -5` across 7 files; test suite adds `private_functions_test.zig` + `build.zig` step).
    - `单文件最大 Zig 净增`: `+18` lines (`packages/cli/src/cli/lint/source.zig`, `<= 50` cap).
    - `seed Zig 净变`: `0`.
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS` (`EFF_RX_ZX=+983`, `unref=0`, `prot_empty=True`).
