# Plan 690 — Self-Closing `<Provider ... />`, Unused `owned ref` Move Fix & `SR-3` Monolithic `ReleaseSmall` Fixed-Point Promotion

> 对照 [todos_self_hosted.md](../../todos_self_hosted.md) `SR-3` 与 [zx_scoped_ref_lifecycle_plan.md](../../zx_scoped_ref_lifecycle_plan.md) §3 `SR-3`（前置：`[x] SR-1`、`[x] SR-2`），并纳入用户新增需求：非包裹自闭合 `<Provider ... />` 统一补齐块尾 `ProviderExit` 与逆序释放（覆盖 `capability`、`context`、`state`、`ref` 四种模式，在 `<If>` 中于 `<Else>` 之前退出），同时修复 `SR-2b` 捕获的 `genz` 未使用 `owned ref` 移交跳过导致 `var __zx_ref_live_N` 未变报错缺陷。本计划不包含任何官网 `packages/website/` 或基准 `skills/blood-as-teacher/` 变更。

## 并发轨道与互斥边界（`--owns`）

- **Track A**（已完成，`tx_rewrite.zx`）：统一在 `hasRewriteScope` 与 `flattenChildren` 中将自闭合 `<Provider ... />` 降低为 `ProviderEnter` + 所属块尾（及 `<If>` 内 `<Else>` 之前）逆序 `ProviderExit`。
- **Track B**（已完成，`scoped_ref_lifecycle_test.zig`、`formatting/rx/cases.ts`）：补充 `SR-2b` 自闭合 `<Provider ref ... />` 编译/作用域/拒例测试与 RX 格式化用例。
- **Track C**（已完成，`runtime_e2e_test.ts`）：补充 `SR-2b` 自闭合 `<Provider ref ... />` 运行时 E2E 与 `SR-3` 25 轮 `SCRUB+GUARD` + `std.testing.FailingAllocator` OOM 零泄漏/零二次关闭 E2E。
- **Track D1**（已完成，`packages/genz/src/analysis/statements/emit/skip_binding.zx`、`constant.rx`）：禁止跳过活跃 `owned ref` 移交的未使用 `ExpressionKind.Reference` 绑定，确保 `consumeMove` 正常清零 `__zx_ref_live_*`。
- **Track D2**（已完成，`packages/genz/src/analysis/scope/bindings/next.zx`、`collect_binding.rx`、`iteration_binding.rx`、`scoped_ref_lifecycle_test.zig`）：同步修复 ZX `Scope` / 循环绑定中未使用 `owned ref` 移交跳过缺陷（保持 `data.borrowed` 跳过防同名遮蔽），并补充回归单测。

## 执行清单

### Part 1 — 统一自闭合 `<Provider ... />` 块尾清理与 `genz` `owned ref` 移交修复

- [x] **Track A**：修改 `tx_rewrite.zx`，为所有 `<Provider ... />` 在块尾与 `<Else>` 前按 LIFO 顺序补发 `ProviderExit`。
- [x] **Track B**：补充 `scoped_ref_lifecycle_test.zig` `SR-2b` 用例与 `formatting/rx/cases.ts` 自闭合 `<Provider ref ... />` 格式化用例。
- [x] **Track C**：补充 `runtime_e2e_test.ts` 自闭合 `<Provider ref ... />` 与 `SR-3` 25 轮压测 / `FailingAllocator` OOM E2E 用例。
- [x] **Track D1**：修复 `statements/emit/skip_binding.zx` 与 `constant.rx`。
- [x] **Track D2**：修复 `scope/bindings/next.zx`、`collect_binding.rx`、`iteration_binding.rx` 并补充 ZX 回归单测。
- [x] 快速验证（pinned `w685-stage3`）：`packages/compiler` `zig build test`、`packages/test` `test-state test-state-runtime`（`149/149` 与 `37/37` 全绿）。

### Part 2 — `SR-3` 单分区 `ReleaseSmall` 三阶段固定点重晋升与收口

- [x] 使用共享清洁 `--cache-dir` 路径完成单分区 `ReleaseSmall`（`-Dgenerated-partitions=0`、`--max-rss-mb 12288`）三阶段冷自编译 `w685-stage3 -> w690-stage1 -> w690-stage2 -> w690-stage3`，核对 `sha256(stage2) == sha256(stage3)` 逐字节一致并清理中间目录。
- [x] 在完全空闲环境下串行执行 3× `scripts/smoke_stage1.py --bin ... --profile release-small-mono`，确认全部 `STAGE1_SMOKE=PASS`、`ast_check=PASS`、墙钟 `<= 12.0s` 且峰值 RSS 无回归。
- [x] 使用新 `stage0` 重编根 `ReleaseFast` `zxc` 并同步至 `packages/cli/zig-out/bin/zxc`。
- [x] 使用新 `stage0` 与更新后的 `zxc` 串行跑通 `packages/compiler` `zig build test` 与 `packages/test`（`test-state-runtime` `37/37`、`test-state` 双档 `149/149`、`test-rx-inference` 双档、`test-rx-text`、`test-rx-formatting` `82/82`、`test-standard-bt9-test-tier` `4/4`）。
- [x] 清理过期 `w685-stage3`，登记 `w690-stage3`，准备审计与提交推送。
