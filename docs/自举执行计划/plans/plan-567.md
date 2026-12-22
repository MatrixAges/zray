# Plan 567: `AR-17`（`DX-22`）— `TypeMerge` 索引收口、线性 `StateBlock` 连续字段更新压平与 `Batch A` 红灯全清

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `AR-17` / `DX-22`
> 前置：`Wave 566` (`63b325d00`) 已提交推送，固定 `stage0`：`.zig-cache/verification-tmp/w566-stage3/bin/zxc-bootstrap`（SHA-256 `b5c8587431f6a54d84c4379d0fd29a97f6baf1ee0b4c34b5d20e3fb44d2fc0ba`，`14.24 MB`，空闲 3× `smoke_stage1.py` 均值 `11.53s`、RSS `439–440 MB`）。
> 门禁：`--diagnosis-gate`（纯编译器/诊断/测试修复波，不混杂 Zig 迁移；严格遵守 `AR-31`，零新公开语法、`SEED_NET <= 0`、`unref == 0`、`REPO_RULES=PASS`、`AUDIT=PASS`、`verify_tier1.py` `Batch A` 8/8 全绿、三阶段自编译验证并确保 `smoke_stage1.py <= 12.0s / <= 1200 MB` 不回退）。
> 策略：严格互斥 `--owns` 并行轨道（注：用户已于 2026-12-22 12:51 切为 `CODEX_DELEGATION=on`，后续波次由 Codex 并发执行、主控串行构建与验收）。

---

## 并发执行轨道

- [x] **Track 567A（`DX-22(1)`：`TypeMerge` `delta_index` 与桶链早退、`row_has_forward` 路径审计与 `eval_comp` `row: 0` 清零）**
    - **OWNS**: `packages/compiler/src/zx/analysis/semantic/merging/**`, `packages/compiler/src/zx/analysis/semantic/types/hash_index/**`, `packages/compiler/src/rx/analysis/inference/expr/**`
    - 已落地：`hash_index/find.zx` 命中早退、`append`/`append_recursive`/`append_step` 全链路 1:1 维护 `delta_index`、修复 `bisimulate_object.zx` 对 `FixedArray`/`AlignedSlice` 递归子类型未递归比较的缺陷、优化 `match_recursive_object.zx` 比较次序、清零 `rx/analysis/inference/expr/` 全部剩余活跃 `row: 0`。

- [x] **Track 567B（`DX-22(2)`：线性 `StateBlock` 连续 `s.f = ...` 字段更新压平）**
    - **OWNS**: `packages/compiler/src/zx/analysis/analyzer/iteration/update/**`, `packages/compiler/src/zx/analysis/analyzer/statements/scopes/**`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/**`, `packages/test/tests/ergonomics/dx123_diagnostics_test.zig`
    - 已落地：在 `Frames.pending_fields` + 非借用内部绑定 `bind_pending.zx` 跟踪连续顶层字段更新，对 RHS `s.field` 读取零 flush 直连解析，并在整对象读/嵌套目标/分支/循环/闭包/生成器/作用域退出点一次性调用 `aggregateBatch` 物化单一 `Object` 节点；在 `scopes/update.zx` 仅对存在后续语句或已有 pending 字段的更新启用延迟（单语句 `StateBlock` 与 `Cursor` 分段零冗余绑定）并在 `cursor/segment.zx`、`enter_pending.zx`（`Lambda`）与 `calls/enter.zx`（`generatorDetect`）补齐 flush 边界；补齐 `dx123_diagnostics_test.zig` 525 步 12 字段 `object_count <= 2` 与异常/别名健全性回归测试。

- [x] **Track 567C（`DX-22(3)` + `DX-27`：清零 `Batch A` 全部失败并统一裸标识符丢弃原语）**
    - **OWNS**: `packages/genz/src/analysis/expressions/driver/**`, `packages/genz/src/analysis/store/**`, `packages/genz/src/analysis/lower_state/emit/discard_operand.zx`, `packages/genz/src/analysis/statements/emit/discard_value.zx`, `packages/genz/src/analysis/statements/row_emit/publish_binding.zx`, `packages/genz/src/analysis/scope/bindings/discard_scope.zx`, `packages/genz/src/analysis/uniqueness/order/placement_prefilter.zx`, `packages/genz/src/analysis/loop_copy/find_subsequent_ref.zx`, `packages/test/tests/rx/runtime/**`, `packages/test/tests/stores/loop/**`
    - 已落地：对齐 `io_compile.zig:70` 至 `"std:sys/io"`（及源码态 `std:fs` 带入的 `"std:simd"`）；修复 `expressions/driver/snapshot/call_input.zx` 与 `regular_args.zx` 透传当前函数 `lower.pending_name.bytes` 解决多状态非入口函数 `StoreContext` 误用 `zx_pending`；定位 `batch_test.zig:84` 为 `568a5b9ed` 引入的真回退并在 `placement_prefilter.zx` 放行含 `StoreGet` 的状态函数；在 `lower_state/emit/discard_operand.zx` 统一收口裸标识符丢弃原语（`_ = &id;`，消除 3 处重复 `wrapAddress` 样板并保持 `_ = allocator;` 兼容）修复 `test-rx-task-output` `switch_then_out`；修复 `loop_copy/find_subsequent_ref.zx` 优先报告真实用户符号而非 `$` 合成临时符号（修复 `ownership-contracts` 152/152）。

- [x] **Track 567D（补齐 `genz` 多字段原地循环状态复用，消除扁平化 `StateBlock` 后 2+ 字段循环退化回整结构拷贝导致的 `+520ms` / `+450 KB` 回退）**
    - **OWNS**: `packages/genz/src/analysis/object_update/**`, `packages/genz/src/analysis/scope/reuse/**`, `packages/genz/src/analysis/scope/bindings/**`
    - 已落地：在 `object_update/match` 放开 `!evaluated` 多字段匹配与 `fallback_previous` 全字段覆盖匹配，在 `scope/reuse` 贯穿 `active_state`/`extra_fields`/`extra_values`/`all_changed` 与 `last <= binding` 判定，在 `object_update/emit/write.zx` 与 `scope/bindings/{collect_binding,collect_branch,reuse}.rx` 落地碰撞安全的多字段原地赋值。

- [x] **主控串行构建与验证**：
    - 已完成 `w566-stage3 -> w567-stage1 -> w567-stage2 -> w567-stage3` 冷态三阶段逐字节不动点（`14.28 MB`、`SHA-256 14e157f6f719097e24ecaf52fd20f330a9212c3516c70242ca12835d38812373`）、空闲隔离 3× `smoke_stage1.py`（`11.27s / 11.26s / 11.44s`，均值 `11.32s`，峰值 RSS `428–432 MB`）、`Batch A` 8/8、`test-dx123`（14/14）、`test-generators`、`test-generators-cursor`、`test-m5-dx11`、`test-ownership-contracts`（152/152）、`test-zc-zero-copy`（`Debug` & `ReleaseSafe`）、`test-arena`（`ReleaseSafe`）、`test-verification`（113/113）、`compiler`/`cli` 单测、`doc_examples_drift`（28/28）、Python 规则单测（33/33）；
    - `check_repo_rules.py`（含 `unref == 0`）、`audit_wave.py --base HEAD --diagnosis-gate --check-serve` 全绿，勾选 `DX-22`/`DX-27`/`AR-17` `[x]`，晋升 `w567-stage3` 并更新 `wave-567.md` 与 `HANDOFF.md`。
