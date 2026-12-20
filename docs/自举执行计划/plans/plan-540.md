# Plan 540: `DX-1` + `DX-2` + `DX-3` Diagnostic Cleanup, Enrichment & CLI Caret Rendering

> Status: Done
> Base `stage0`: `.zig-cache/verification-tmp/w539-stage3/bin/zxc-bootstrap` (`12.83 MB`, `13,455,232 B`, SHA-256 `50ef6813795d271854f95d1752fe695482269dc3f917d6d81ad571b5c72e0356`)

## Goals & Constraints

- Execute `DX-1` (remove obsolete `<Store>` / `Store setter` diagnostics), `DX-2` (enrich type/field/arity/bare-symbol/const/RX-policy diagnostics), and `DX-3` (CLI source-line + `^` caret diagnostic rendering).
- Do NOT implement `M1..M6` (awaiting user confirmation in `docs/todos_self_hosted.md`).
- Gate: `--diagnosis-gate` (`AUDIT=PASS POW=EXEMPT(diagnosis)`), `unref == 0`, `REPO_RULES=PASS`, `format.mjs --check`, steady-state `smoke_stage1.py <= 12.0s` & `<= 1200 MB` RSS.

## Disjoint Parallel Tracks (`Workspace="inherit"`, NO `zig build` in subagents)

### Track 1 — `DX-1`: Clear Obsolete `<Store>` / `Store setter` Diagnostics

- **Owns**:
    - `packages/genz/src/analysis/loop_copy/format.zx`
    - `packages/compiler/src/zx/frontend/parser/body/grammar/statement.zx`
    - `packages/compiler/src/zx/frontend/parser/program/private/parse_params.zx`
    - `packages/compiler/src/zx/analysis/analyzer/stores/`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/cursor/request.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/scopes/next.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/imported/enter/enter.zx`
    - `packages/compiler/src/zx/analysis/semantic/resolving/batch/store_issue.zx`
    - `packages/compiler/src/rx/analysis/call/issue.zx`
    - `packages/compiler/src/rx/analysis/project/mixed/body/workflow/const.zx`
    - `packages/compiler/src/rx/analysis/project/mixed/zx.zig`
    - `packages/compiler/src/rx/analysis/project/signatures.zig`
- [x] Replace all 5 `"move shared state to <Store>"` in `loop_copy/format.zx` with `"move shared state to <State>"`.
- [x] Replace obsolete `Store setter` / `Store` / `stores` wording across the 11 compiler files above with `<State>` / `state update` / `State writer`.

### Track 2 — `DX-2`: Enrich Type, Field, Arity, Bare-Symbol Syntax, Constant & RX Policy Diagnostics

- **Owns**:
    - `packages/compiler/src/zx/analysis/analyzer/expressions/describe_type.zx` (new)
    - `packages/compiler/src/zx/analysis/analyzer/expressions/coerce.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/operators/binary.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/objects/conform.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/projections/field.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/projection.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/atomic_target.zx`
    - `packages/compiler/src/zx/frontend/parser/body/grammar/{block,branch,selection,update}.zx`
    - `packages/compiler/src/zx/frontend/parser/expressions/grammar/match.zx`
    - `packages/compiler/src/zx/analysis/constants/const.zx`
    - `packages/compiler/src/rx/analysis/expression/parse_attr/policy_issue.zx`
- [x] Add `describe_type.zx` (bounded depth/iteration human-readable type formatter).
- [x] Enrich `coerce.zx` and `operators/binary.zx` with `(expected ${expected_name}, got ${actual_name})`.
- [x] Enrich `objects/conform.zx` (missing/extra field names), `projections/field.zx` (unknown field name) + update `traversal/projection.zx` prefix check.
- [x] Enrich `calls/atomic_target.zx` (method name & expected/actual arity).
- [x] Fix bare-symbol syntax messages in `block.zx`, `branch.zx`, `selection.zx`, `update.zx`, and `match.zx`.
- [x] Update `constants/const.zx` and `parse_attr/policy_issue.zx` messages.

### Track 3 — `DX-3`: CLI Diagnostic Source-Line Context & `^` Caret Rendering

- **Owns**:
    - `packages/cli/src/cli/compilation/output_issue.zx`
    - `packages/cli/src/cli/rx/checking/diagnostic.zx`
- [x] Track `line_start` / `line_end` in `output_issue.zx`, keep line 1 unchanged, and append source line + `^` caret when valid UTF-8 and line length `<= 240`.
- [x] Ensure `diagnostic.zx` also emits source-line + `^` caret when `source.isNotNull` (including when `position.isNotNull`).

## Serial Integration & Verification (Main Executor)

- [x] Kill all 3 subagents after completion, verify formatting and `check_repo_rules.py --base HEAD --check-serve`.
- [x] Build `w540-stage1` from `w539-stage3`, run targeted suites (`compiler`, `cli`, `ergonomics`, `state`, `fs3a`, `fs2b`, `toolchain`, and exact-string test suites), update any obsolete exact-string assertions, and add `packages/test/tests/ergonomics/dx123_diagnostics_test.zig`.
- [x] Clean 3-stage fixed point (`w540-stage1 -> w540-stage2 -> w540-stage3`, bit-exact `stage2 == stage3`) + 4 isolated `smoke_stage1.py` runs.
- [x] Full regressions, `unref == 0`, `format.mjs --check`, `REPO_RULES=PASS`, `AUDIT=PASS --diagnosis-gate`.
- [x] Promote `w540-stage3`, mark `DX-2..3` `[x]` in `docs/todos_self_hosted.md` (`DX-1` keeps `[ ]` pending the newly cataloged 37 remaining `"Store"` occurrences), write `wave-540.md` & `HANDOFF.md`, commit `feat(...)` & push.
