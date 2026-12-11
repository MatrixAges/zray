# Wave 273: Ergonomics Wave C1 — Repo-Wide Variadic `pick`/`omit` Migration, Array Compat Removal & Rule/Skill Docs Sync

- **Date**: 2026-12-11
- **Stage0 Used**: `w272-stage3` (`11.22 MB`, SHA-256 `df62316a8473700e031fdd77e04f12cca838db245cfa7ab82a8f6ee087592b9a`) -> validated with `w273-stage1` (`11.22 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Switched the entire repository from legacy `.pick([...])` / `.omit([...])` to variadic string-literal arguments (`.pick("a", "b")` / `.omit("c")`), removed array-wrapped compatibility paths in the ZX and RX compiler frontends/analyzers, synced internal rules and user-facing RX skills with E1–E5 ergonomics conventions, and kept `PROD_ZIG +0/-0 NET=0` (`SEED_NET=0`, `0` ownership conflicts).

## 1. Key Changes

1. **Deterministic Repo-Wide `pick` / `omit` Variadic Migration**:
    - Pilot (`packages/core`, `packages/lint`): Rewrote `20` `.zx`/`.rx` files (`23` calls) using a token-aware E5-compliant migration script (`<= 3` args <= 90 cols single-line, `>= 4` args or `> 90` cols or comments multiline), and verified `zxc lint` + `zxc fmt --check` cleanly before expansion.
    - Full Expansion (`packages/genz`, `packages/compiler/src`, `packages/cli/src`, `packages/pkgs/src`, `packages/test` fixtures): Rewrote `1,443` `.zx`/`.rx` files (`2,260` calls), plus `packages/test/tests/ownership/returns_test.zig:2107`.
    - Total rewritten: **`1,463` `.zx`/`.rx` files / `2,283` calls** (+ `returns_test.zig`). Also fixed all `26` modified `.zx`/`.rx` files that had pre-existing E5 formatting mismatches (4+ element tuple types/destructurings) with `zxc fmt --write`, achieving 100% `zxc fmt --check` pass across all modified `.zx`/`.rx` files.
2. **Legacy Array Compat Removal & Compiler Self-Hosted Cleanup**:
    - `packages/compiler/src/zx/analysis/analyzer/expressions/selection/const.zx`: Updated `static_fields_message` to `"object selection fields must be string literals"`.
    - `packages/compiler/src/zx/analysis/analyzer/expressions/selection/keys.zx`: Removed single-list `[...]` unpacking compat branch.
    - `packages/compiler/src/zx/analysis/analyzer/expressions/selection/select.zx`: Replaced the sole workspace `std:utils` `pick(in, ["source", "node", "offset"])` call with `in.pick("source", "node", "offset")` and removed the unused `"std:utils"` import.
    - `packages/compiler/src/zx/frontend/syntax/program/order/selection.zx` & `packages/compiler/src/rx/analysis/value_rules/selection.zx`: Removed single-list compat branches (`const head = call.head`, `const count = call.count` / `offset`).
    - `packages/compiler/src/rx/analysis/expression/parse_attr/policy_issue.zx`: Updated `Issue.SelectionArity` / `Issue.SelectionArray` messages.
    - `packages/test/tests/ergonomics/builtin_properties_test.zig`: Removed `legacy_pick` / `legacy_omit` positive assertions and added ZX (`in.pick(["a"])`, `in.omit(["b"])`) + RX (`$in.pick(["a"])`) negative compile-error tests confirming `"string literal"` rejection.
3. **Rule & Skill Documentation Sync**:
    - Updated `packages/compiler/src/{rx,zx}/README.md`, `packages/skills/rx/编码约定.md` (variadic `pick`/`omit`, updated flexible-wrapping cross-reference, added zero-cost builtin shortcut properties section), `rules/RX开发约定.md`, and `rules/代码规范.md`.

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w273-stage1`, `11.22 MB`)**: **`wall=10.06s, max_rss=298MB, bin=11.22MB`** (`infer 4958ms, emit 4207ms, write 285ms`), **`STAGE1_SMOKE=PASS`**.
- **Tier 1 Regression Matrix (`-Dstage0=w273-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `test-ergonomics`, `test-walk`, `test-private-functions`, `test-collections-find-append`, `test-literals-patterns`, `test-rx-union-switch`, `test-rx-inference`, `test-integer-widening`, `test-ownership-contracts`, `test-loop-string-copy`, `test-map-set`, `test-rx-state-app` -> **`12/12` suites passed (`exit 0`, 0 leaks)**
    - `packages/compiler`: `zig build test-rx test` -> **`exit 0`**
    - `packages/cli`: `zig build` + `zig build test test-stores` -> **`exit 0`**
    - `packages/pkgs`: `zig build` -> **`exit 0`**
- **Line & Rule Audits**:
    - `PROD_ZIG +0/-0 NET=0` (`MAX_SINGLE=+0`, `SEED_NET=+0`, `unref=0`).
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`**.
