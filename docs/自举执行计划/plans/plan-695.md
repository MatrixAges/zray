# Plan 695 — `LG-4`: 仓内极简泛型规范同步、文档示例漂移测试与 `AR-14` 收口

> 对照 [todos_self_hosted.md](../../todos_self_hosted.md) `LG-4`（前置：`LG-1` `c6e6fdfdb`、`LG-2` `3aba55edc`、`LG-3` `9ab0ffb1d`）。
> 范围红线：**严禁触碰 `packages/website/`**。

## 并发执行轨道（2 轨严格互斥，`Gemini Helium (XHigh)`，`Workspace="inherit"`）

- **轨道 4A（`Internal Generics Docs Track A`）**
    - `--owns`: `SKILL.md`, `rules/代码规范.md`
    - [x] `SKILL.md`：更新 §2.1 具名默认导出 `0..N` 直接参数、在 §2.3 末新增半页 `#### 极简泛型与具名多参默认导出（四铁律）`、在 §2.7 补充 `index.zx` Barrel 再导出 `Seq`/`Cursor` 生成器、在 §4.3 `zxc lint` 表补充泛型声明与调用规则行。
    - [x] `rules/代码规范.md`：更新 §2 生成器与 barrel 说明及具名默认导出说明、新增 `### ⑤ 极简泛型四铁律与具名多参默认导出`（含可独立通过 `zxc` 检查/格式化/lint 的 `zx` 示例）、在 §6.1 `zxc lint` 表补充泛型规则行。

- **轨道 4B（`Design Doc and Drift Test Track B`）**
    - `--owns`: `docs/zx_design_doc.md`, `packages/test/tests/ergonomics/doc_examples_drift_test.ts`
    - [x] `docs/zx_design_doc.md`：修订 §4.6/§11/§14.2/§15/§16 中的过时“禁止用户泛型/仅单参数”表述，新增 `### 4.9 极简泛型与具名多参默认导出`（含可独立校验 `zx` 示例）并同步 §6.5。
    - [x] `packages/test/tests/ergonomics/doc_examples_drift_test.ts`：新增极简泛型、具名零参/多参默认导出、Barrel `Seq<T>` 再导出及 4 条负例（`call-site-type-args`、`unused-type-param`、裸 `T` 运算、无标注未决推导）校验用例（不含官网断言）。

## 主控验证与收口

- [x] 回收 2 个子代理后运行 `node packages/test/tests/ergonomics/doc_examples_drift_test.ts` 与 `zig build test-doc-examples`（100% PASS）。
- [x] 跑通 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`、`check_repo_rules.py`、`git diff --check` 且确认 `packages/website/` 零改动。
- [x] 勾选 `docs/todos_self_hosted.md` 中 `[x] LG-4`、`[x] LG-1..4` 总表与专项行以及 `[x] AR-14`，更新 `wave-695.md` 与 `HANDOFF.md`（指向 `KIT-1`），提交推送并交回规划 `KIT-1`。
