# Wave 341: Sync §4 Docs & Close `zx_private_helpers_and_walk_plan.md` (`100% [x]`)

- **Date**: 2026-12-12
- **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w336-stage3/bin/zxc-bootstrap` (`11.82 MB` / `12,389,328 B`, SHA-256 `bb262ff4e63806b462cb8ccd8f56935a9b344db3f3811d529e4dacd544e00912`)
- **Wave Type**: Pure Documentation & Specification Closure Wave (`PROD_ZIG +0/-0 NET=0`, skipped build/perf benchmarks per `AGENTS.md`)

## 1. §1 State-Machine Directory Final Disposition

1. **Migrated to Built-in `walk` + Private Helpers (`4` complete directories)**:
    - `compiler/src/zx/ir/canonical/scopes/` (Wave 337: `35 -> 33` files, eliminated `17`-variant `Phase` & `Frames` 4-column stack)
    - `compiler/src/rx/syntax/document/` (Wave 338: `40 -> 37` files, eliminated `frames: Node[]` XML element stack)
    - `genz/src/analysis/statements/traversal/` (Wave 339: `55 -> 53` files, eliminated `parents: Frame[]`, `Frame`, `Action.Descend`, `frame.zx`, & `run_start.zx`)
    - `compiler/src/rx/analysis/program/statements/traversal/` (Wave 340: eliminated `parents: Frame[]` push/pop stack in `walk.zx`)
2. **Evaluated & Explicitly Retained Non-Tree-Walk Architectures (`4` remaining §1 entries)**:
    - `compiler/src/zx/analysis/analyzer/statements/traversal/` & `analyzer/expressions/traversal/`: yields on every expression boundary to RX orchestration (`step.rx` / `advance.rx`), not a standalone pure-ZX tree walk.
    - `compiler/src/zx/frontend/parser/body/`: interleaved mutually-recursive coroutine with `parser/expressions` via `suspend.zx`/`resume.zx` (`expression_frames` + `frames`).
    - `genz/src/analysis/uniqueness/order/` & `genz/src/printer/`: hot-path `emit` reverse-push flat action/token worklists where replacing reverse worklists with post-order `walk` frames introduces unnecessary stack-frame overhead against the `12.0s` `smoke_stage1.py` redline (`10.31s` current).

## 2. §4 Specification Sync & Checklist Closure

1. **`docs/zx_design_doc.md`**: Added file-private pure helper layout step `#5` in `§3.1` alongside already-synced `§8.1` (`walk`), `§14.4`, and `§15` item 2.
2. **`docs/deepthink_optimization.md`**: Updated constitutional wording from “一文件一函数” to “一文件一公开函数” (`line 14`, `59`, `135`, `140`) and updated workstack phrasing (`line 47`) to reference built-in `walk`.
3. **`rules/代码规范.md`**: Added ZX bullets for file-private pure helpers (placement, `1–3` positional params, acyclic DAG, purity, unused check, `>6` hint) and built-in `walk` vs explicit hot-path flat worklists/coroutines.
4. **`rules/RX开发约定.md`**: Clarified that `<Call fn="..." />` resolves only exported public functions and rejects ZX file-private functions.
5. **`packages/skills/rx/编码约定.md`**: Added user-facing section `## 文件内私有纯函数与结构化遍历（walk）` with examples and constraints (no internal compiler paths).
6. **`docs/zx_private_helpers_and_walk_plan.md` & `docs/todos_self_hosted.md`**: Ticked `[x]` on final closure items.

## 3. Gate Audits

| Check            | Command                                                                                          | Result                                    |
| :--------------- | :----------------------------------------------------------------------------------------------- | :---------------------------------------- |
| Repo Rules Tests | `PYTHONPATH="$PWD/scripts" python3 -m unittest scripts/test_repo_rules.py`                       | **`26/26 OK`**                            |
| Repo Rule Guard  | `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`                          | **`REPO_RULES=PASS`**                     |
| Wave Audit       | `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve` | **`AUDIT=PASS`** (`PROD_ZIG +0/-0 NET=0`) |
