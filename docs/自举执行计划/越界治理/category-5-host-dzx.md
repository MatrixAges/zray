# 类别 5：业务包 `*_host.d.zx` 与 RX `<Call fn="host.*">`

> 返回：[越界写法治理清单](../越界写法治理清单.md)

## 五、类别 5：业务包 `*_host.d.zx` 与 RX `<Call fn="host.*">`（🟡 持续收敛）

> Wave 136 实测。除 Core 和 Std 外有 **50** 个生产 `.d.zx` 文件，含 **15** 个函数声明。计入 Core 为 51 个声明，计入 Std 为 241 个。RX 中 `fn="host.*"` 为 0。

### Top 宿主接口文件收敛清单

- [ ] **`compiler/rx/analysis/project/workflow/host/`**（`mixed.d.zx` 71、`flow.d.zx` 50、`projections.d.zx` 45、`constraints.d.zx` 42、`prepare.d.zx` 39、`body.d.zx` 30）
- [ ] **`compiler/zx/modules/project/execution/project.d.zx`**（53）
- [ ] **`cli` 宿主层**（`cli/lint/host.d.zx` 47、`cli/rx/execution/backend/host.d.zx` 45、`cli/compilation/host.d.zx` 40、`cli/rx/execution/host.d.zx` 36、`cli/publication/host.d.zx` 34、`package/workspace/host.d.zx` 31）
- [ ] **`genz` 宿主层**（`ast/rows/write.d.zx` 40、`uniqueness/program/driver/native.d.zx` 37、`expressions/evaluate/{module,iteration,function}.d.zx` 各 31）
- [ ] **`compiler/backends/zig/output_host.d.zx`（38）与 `compiler/verification/host.d.zx`（35）**

---
