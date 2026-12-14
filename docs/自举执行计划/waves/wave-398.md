# Wave 398: H-L1 清零 lint 与 compiler 非硬件超 360 行 `.zx` 模块

**结论**：完成 `H-L` 批次 1（`lint` 2 个 + `compiler` 非 hardware 目录 7 个）共 9 个超 360 行 `.zx` 文件的按职责拆分（`>360L` 非 `.d.zx` 文件总数由 `30` 降至 **`21`**，`packages/lint` 已清零为 `0`），全部 21 个新改 `.zx` 文件均控制在 `≤ 338` 行且不带 `--max-lines` 通过 `zxc lint --no-comments`；全量验证与门禁通过。

- **Smoke**: `bin=12.99 MB`（`13,620,416 B`，`Segment __TEXT=13,414,554 B`，净变化 `0 B`），`wall=8.80s`（首轮 `8.34s`），`max_rss=280MB`
- **Verify**: `Tier 1 12/12 PASS (475.5s)`, 6 项定向测试（含 `test-state-runtime 21/21`）PASS, 21 文件及 `packages/lint/src` 无 `--max-lines` `zxc lint --no-comments exit=0`, `ownership total=0`, `unref=0`, `REPO_RULES=PASS`, `AUDIT=PASS`

## 核心改动

- **`packages/lint/src/semantic/shortcut/`（`lint` 清零）**：提取 [expr_text.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/semantic/shortcut/expr_text.zx)（55L，共享 span 校验与去空白文本提取）与 [bound_const.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/semantic/shortcut/bound_const.zx)（135L），将 `narrow_append.zx`（400L→251L）与 `search_cond.zx`（372L→327L）拆至 `≤ 360L`。
- **`packages/compiler` 内建属性与 RX 叶子推导**：提取 [string_builtin.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/string_builtin.zx)（133L）、[sequence_slice.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/sequence_slice.zx)（144L）、[float_builtin.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/float_builtin.zx)（209L）与 [call_prepare.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/inference/expr/leaf/call_prepare.zx)（246L），收敛 `sequence.zx`（480L→250L）、`scalar_builtin.zx`（460L→274L）与 `leaf_prepare.zx`（377L→174L）。
- **`packages/compiler/src/rx/analysis/app_state/adapter_ir/`**：提取 `filter_body.zx`（229L）、`filter_rebuild.zx`（218L）、`remove_many.zx`（277L）、`many_body.zx`（322L）、`select_all.zx`（303L）与 `extra_fallback.zx`（118L），收敛 `reducer_remove.zx`（671L→178L）、`reducer_many.zx`（466L→251L）、`selector.zx`（448L→194L）与 `initial.zx`（431L→338L）。
- **Diff**: 9 个超长模块拆分为 21 个职责模块（`new_files=12`, `EFF_RX_ZX +261`, `raw +2475/-1954 net +521`, `micro_wrap=0`），生产 `.zig` `+0 -0`，`SEED_NET=+0`。
