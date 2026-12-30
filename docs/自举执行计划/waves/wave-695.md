# Wave 695 — `LG-4`: 仓内极简泛型规范同步、文档示例漂移测试与 `AR-14` 收口

- **结论**：按 [plan-695.md](../plans/plan-695.md) 完成 `LG-4` 并收口 `LG-1..4` 与 `AR-14`：在 `SKILL.md`、`rules/代码规范.md`、`docs/zx_design_doc.md` 同步不超过半页的极简泛型四铁律、具名 `0..N` 直接参数默认导出与 `index.zx` Barrel 再导出 `Seq`/`Cursor` 生成器说明，扩展 `doc_examples_drift_test.ts` 并通过 `test-doc-examples`（零触碰 `packages/website/`）。
- **Metrics**：`test-doc-examples=7/7 PASS (1m28s, checked=107 zx=74 rx=33)` | `AUDIT=PASS (PROD_ZIG=+0, SEED_NET=+0)` | `REPO_RULES=PASS`
- **核心改动**：
    - `SKILL.md`：更新 §2.1 具名 `0..N` 默认导出、§2.3 末新增半页 `#### 极简泛型与具名多参默认导出（四铁律）`、§2.7 补充 Barrel 再导出生成器、§4.3 补充泛型 lint 规则行。
    - `rules/代码规范.md`：同步 §2 说明、新增 `### ⑤ 极简泛型四铁律与具名多参默认导出`（含可独立校验 `LookupResult.Hit(v)` / `LookupResult.Miss` 限定变体示例）与 §6.1 lint 规则行。
    - `docs/zx_design_doc.md`：修正 §4.6/§11/§14.2/§15/§16 过时表述，新增 `### 4.9`（含可独立校验示例）并同步 §6.5。
    - `packages/test/tests/ergonomics/doc_examples_drift_test.ts`：新增极简泛型、具名零参/多参默认导出、Barrel `Seq<T>` 再导出、`main.rx` 编排校验及 4 条负例（`call-site-type-args`、`unused-type-param`、裸 `T` 运算、无标注未决推导）。
- **Diff 摘要**：`8` 文件（含 `todos_self_hosted.md` 勾选 `[x] LG-4` / `[x] LG-1..4` / `[x] AR-14`、`plan-695.md`、`wave-695.md`、`HANDOFF.md`；`packages/website/` 未改）；下一步规划 `KIT-1`（`packages/kit` 4 类核心泛型试点 + 四方同构基准实验室）。
