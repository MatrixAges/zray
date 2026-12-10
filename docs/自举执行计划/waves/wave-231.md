# Wave 231 归档：P0 Step B 试点 2（机制 4）—— 精准编译期所有权冲突诊断与 `--check-ownership`（覆盖直线/分支/可变被调/ZX `loop`/RX `<Loop>`）

- **基线提交**：`master@a96a2d2ca`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **Step B（机制 4）** —— 在保持零 `'a` 标注、零运行时 GC 与零手写 Zig 退回前提下，补全全语言层面的隐式 COW / 所有权冲突诊断模型（直线后续引用、别名绑定、循环外捕获、可变被调、`Object` 字段投影、`copy(...)` 豁免、ZX `loop` 与 RX `<Loop>`），在 `genz` 公开 `analyzeOwnershipConflicts` / `formatConflict`，并在 CLI 接入 `zxc check --check-ownership` 与 `.rx` 文件分析，为 Step B 显式 `copy(...)` 全仓迁移与后续隐式 COW 编译期硬报错奠定精确诊断基础。

## 1. 改动摘要

1. **纯 `Copy` 一元表达式放行与诊断数据模型扩展（[qualify.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx)、[model.zx](../../../packages/genz/src/analysis/loop_copy/model.zx)、[is_transferred.zx](../../../packages/genz/src/analysis/loop_copy/is_transferred.zx)、[seed_frames.zx](../../../packages/genz/src/analysis/loop_copy/seed_frames.zx)）**：
    - [qualify.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx) 新增 `ExpressionKind.Unary` 分支，显式放行 `UnaryOperator.Copy` 产生独占结果，避免错误降级为共享输入。
    - [model.zx](../../../packages/genz/src/analysis/loop_copy/model.zx) 新增 `WarningKind.MutatingCall`、五类精确归因枚举 `ConflictReason`（`SubsequentRef`、`AliasBinding`、`LoopCapture`、`BorrowedInput`、`SharedStorage`），扩展 `Warning`（`reason`, `in_loop`）、`Frame`（`loop_expr?: u32`）、`AnalyzeInput`（`written: bool[][]`, `include_non_loop: bool`）及 `FormatInput`（`strict: bool`）。
    - [is_transferred.zx](../../../packages/genz/src/analysis/loop_copy/is_transferred.zx) 增加 `slot_offset: u64` 与边界校验 `in.slot_offset < integers.widen(end_slot - first_slot)`；[seed_frames.zx](../../../packages/genz/src/analysis/loop_copy/seed_frames.zx) 同步初始化 `loop_expr`。
2. **分形模块化冲突定位器（全纯 ZX，均通过 `zxc fmt --write && zxc lint` 0 错误）**：
    - [expr_mask.zx](../../../packages/genz/src/analysis/loop_copy/expr_mask.zx)：标记表达式子树掩码以排除操作本身对自身节点的误报；
    - [control_bindings.zx](../../../packages/genz/src/analysis/loop_copy/control_bindings.zx) 与 [local_bindings.zx](../../../packages/genz/src/analysis/loop_copy/local_bindings.zx)：收集 `Control`/`Iteration`/`Scope` 局部绑定；
    - [aliases_related.zx](../../../packages/genz/src/analysis/loop_copy/aliases_related.zx) 与 [bound_in_loop.zx](../../../packages/genz/src/analysis/loop_copy/bound_in_loop.zx)：跟踪派生别名（`Slice`/`OptionalValue`/`Some`/`Call`），并在解析循环内绑定时剔除由外层环境元组降维传入的 `Capture` / `TupleField` / `Field`（比对 `cond_sym` / `param_sym`），精确定位外层捕获 `LoopCapture`；
    - [find_subsequent_ref.zx](../../../packages/genz/src/analysis/loop_copy/find_subsequent_ref.zx) 与 [subsequent_witness.zx](../../../packages/genz/src/analysis/loop_copy/subsequent_witness.zx)：检索 `e_start >= op_span_end` 且非 `op_expr_id` 子树内的最早后续存活引用（过滤无关兄弟字段读），按 `LoopCapture -> SubsequentRef -> AliasBinding -> BorrowedInput -> SharedStorage` 归因；
    - [inspect_call.zx](../../../packages/genz/src/analysis/loop_copy/inspect_call.zx)：在 `include_non_loop` 开启时识别可变被调（`written[callee][s] && !isTransferred`）并支持解析结构化 `Object` 字段变更；
    - [inspect_expr.zx](../../../packages/genz/src/analysis/loop_copy/inspect_expr.zx)、[collect_body.zx](../../../packages/genz/src/analysis/loop_copy/collect_body.zx)、[analyze.zx](../../../packages/genz/src/analysis/loop_copy/analyze.zx)、[format.zx](../../../packages/genz/src/analysis/loop_copy/format.zx)：贯通 `strict` 与非循环冲突收集，输出 `error[ownership-conflict]` 精确行号与建议改写方式（移除后续引用 / 显式 `copy(...)` / `<Store>`），同时保持旧模式 `warning[perf-loop-copy]` 兼容。
3. **`genz` Zig 桥、CLI `--check-ownership` 与 `.rx` 检测支持（[render.zig](../../../packages/genz/src/zx/render.zig)、[const.zx](../../../packages/cli/src/arguments/const.zx)、[model.zx](../../../packages/cli/src/arguments/model.zx)、[initial.zx](../../../packages/cli/src/arguments/initial.zx)、[scan.zx](../../../packages/cli/src/arguments/scan.zx)、[options.zx](../../../packages/cli/src/arguments/options.zx)、[lint_options.zx](../../../packages/cli/src/arguments/lint_options.zx)、[classify_inputs.zx](../../../packages/cli/src/cli/loop_copy/classify_inputs.zx)、[walk_step.zx](../../../packages/cli/src/cli/loop_copy/walk_step.zx)、[loop_copy.zig](../../../packages/cli/src/cli/loop_copy.zig)、[main.zig](../../../packages/cli/src/main.zig)）**：
    - `render.zig` 暴露 `analyzeOwnershipConflicts` 与 `formatConflict`；CLI 解析新增 `--check-ownership` 参数并在 `loop_copy` 诊断通道原生支持 `.rx` 文件（通过 RX 推导并检查 `<Loop>` 所有权冲突）。
4. **7 项所有权冲突与 `<Loop>` 回归测试（[build.zig](../../../packages/test/build.zig)、[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 新增覆盖：直线后续索引冲突、派生别名视图 + 逆序零冲突、`copy(a)` 消解、可变被调冲突 + `copy(a)` 消解、ZX `loop` 外层捕获 + `copy` 消解、ZX `loop` 状态字段别名、以及通过 `rx.parseXml` + `rx_analysis.project.infer` 实测 RX `<Loop>` 步进状态别名变更冲突。

## 2. 量化结果与验证证据（对照 `w230-stage2`）

- **自举产物与三阶段不动点**：
    - `w231-stage2`：**`11,469,968 B`（`10.94 MB`）**、`Segment __TEXT = 11,258,706 B`；`sha256(w231-stage2) == sha256(w231-stage3) == b4f09b611a0f094c92addac0ddd933223bd0c3a16f2878e749a68cd3b69ae181`（`w231-stage1` `smoke_stage1.py` `7.68s / 253 MB / 10.94 MB`），已晋升 `.zig-cache/.cleanup-keep` 第 1 行。
- **性能、端到端基准与 `zx_weaken` 存量基线**：
    - `smoke_stage1.py`（`main.json`，`w231-stage2`）：**`wall=6.59s / max_rss=245 MB / bin=10.94 MB`**（`infer 1883ms, emit 3849ms, write 274ms`，`STAGE1_SMOKE=PASS`）。
    - `/usr/bin/time -l` 全冷运行（`--partitions 4`，空 `fn_cache`）：
        - `main.json`：**`6.60s real / 298.8 MiB`**（`313,262,080 B`, `peak 289.9 MiB`；`infer 1867ms, emit 3935ms, write 549ms`）；
        - `execution.json`：**`7.70s real / 344.4 MiB`**（`361,119,744 B`, `peak 339.6 MiB`；`infer 2430ms, emit 4484ms, write 543ms`）。
    - `zx_weaken` / COW 存量审计（`w231-stage2` 输出，作为下波全仓迁移基线）：
        - `main`：`weaken_calls=344`（`158` 文件）、`.cap=0` `5,117`、`zxReserve=81`、`zxRenew=127`、`zxReserveExclusive(true)=3,607`；
        - `execution`：`weaken_calls=359`（`124` 文件）、`.cap=0` `3,544`、`zxReserve=369`、`zxRenew=164`、`zxReserveExclusive(true)=3,212`。
    - `calc.zx`（`--mode app --optimize small`，`w231-stage2` 重编之 `packages/cli/zig-out/bin/zxc`，`166,248 B`，输出 `'42'`）：
        - 空 `ZXC_CACHE_DIR` + 空 `ZIG_GLOBAL_CACHE_DIR`（`--no-cache`）：**`4.00s real / 311.6 MiB`**（`peak 72.4 MiB`）；
        - `B1`（`--no-cache`）：**`1.34s real / 309.7 MiB`**；
        - 暖填充：**`4.06s real / 312.6 MiB`**；暖增量复用：**`0.61s real / 163.2 MiB`**。
    - Live CLI `--check-ownership` 验证：`loop_cap.zx` 精确输出 `error[ownership-conflict]: list.push on 'base' cannot consume exclusively because 'base' is captured from outside the enclosing loop at line 13; pass it through loop state, wrap with explicit copy(base), or move shared state to <Store>`（`exit=1`）；`clean_copy.zx` `exit=0`。
- **回归矩阵**：
    - **`test-ownership-contracts`**（`ReleaseSafe`）：**`117/117` 全绿**（+7 项所有权冲突与 RX `<Loop>` 测试）；
    - **`test-loan-lifetime-prototype`**（`ReleaseSafe`）：Node **`6/6`**（`416710` 次比较）+ Zig **`10/10`**（`24/24` 步）全绿；
    - **`test-map-set`**：**`10/10` 全绿**；**`test-loop-string-copy`**：**`4/4` 全绿**；
    - **`packages/compiler`**：`test-rx`（**`380/380`**）与 `test`（**`39/39`**）全绿。

## 3. 下步推进

- **P0 Step B 试点 3（清查全仓剩余隐式 COW 快照点并显式迁移为 `copy(...)`，随后启用隐式 COW 共享中间态编译期硬报错并彻底退役 `zx_weaken`）**。
