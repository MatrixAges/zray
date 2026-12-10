# Wave 236 归档：P0 严格无标注生命周期模型 Step B Pilot 3a（分支臂池防驱逐收敛 + 写槽精确归因与深层字段剥离）

- **基线提交**：`master@9524e28d2`（沿用已晋升之 `w235-stage2` 引导器，Tier 1 快验、`PROD_ZIG NET=0`）
- **轨道定位**：按 [HANDOFF.md](../HANDOFF.md) 恢复 **P0 严格无标注生命周期模型 Step B Pilot 3** —— 先消解全仓 `ZXC_CHECK_OWNERSHIP=1` `807` 基线中的两类核心结构性误报与错归因：
    1. 修复 `uniqueness/sites` 内嵌 4 元素 FIFO `a/b/c/d` 在多级条件链中驱逐早先分支臂引发整链 `Usage.Shared` 感染的问题；
    2. 修复 `loop_copy` 在 `Object`/`Tuple` 参数传参时忽视 `bad_slot.value` 而错怪首个聚合字段（如只读 `in.path`）以及仅剥离单层 `Field` 漏识别 `in.state.frames` 后续引用的问题。

## 1. 改动摘要

1. **分支臂祖先收敛池 `arm_pool`（[const.zx](../../../packages/genz/src/analysis/uniqueness/sites/const.zx)、[model.zx](../../../packages/genz/src/analysis/uniqueness/sites/model.zx)、[enter.zx](../../../packages/genz/src/analysis/uniqueness/sites/enter.zx)、[step.zx](../../../packages/genz/src/analysis/uniqueness/sites/step.zx)、[trace.zx](../../../packages/genz/src/analysis/uniqueness/sites/trace.zx)、[walk.zx](../../../packages/genz/src/analysis/uniqueness/sites/walk.zx)、[hash_frame.zx](../../../packages/genz/src/analysis/uniqueness/sites/hash_frame.zx)、[same_frame.zx](../../../packages/genz/src/analysis/uniqueness/sites/same_frame.zx)、[grow_buckets.zx](../../../packages/genz/src/analysis/uniqueness/sites/grow_buckets.zx)、[record_frame.zx](../../../packages/genz/src/analysis/uniqueness/sites/record_frame.zx)、[publish.zx](../../../packages/genz/src/analysis/uniqueness/sites/publish.zx)、[exclusive.zx](../../../packages/genz/src/analysis/uniqueness/sites/exclusive.zx)）**：
    - 在 `Frame` / `Site` / `Columns` 中用只追加 `arm_pool: u32[]`（`arm_first: u32` + `arms: u32`）替代固定 `a, b, c, d`，将容量扩至 `arm_capacity = 12` 并设置单根去重预算 `arm_frame_budget = 192`；
    - 将 `enter` 调用收敛到 `trace.zx`（`Step` 恢复纯标量，保持 `arm_pool` 在 `walk`/`trace`/`enter` 内独占传权、`reserveExclusive(..., true, 0)` 零整池拷贝）；
    - 在 [enter.zx](../../../packages/genz/src/analysis/uniqueness/sites/enter.zx) 中实现**祖先包含替换**（深层新区域直接替换其直系祖先 `last`，解决 `chunks.zx` 等 12 层 `if/else if` 嵌套链占位爆炸）与超预算 **4 窗口滑动回退**，既遏制指数菱形路径的 RSS 膨胀，又不丢失局部条件互斥证据。
2. **精确写槽下钻与深层字段剥离（[resolve_slot_expr.zx](../../../packages/genz/src/analysis/loop_copy/resolve_slot_expr.zx)、[peel_root.zx](../../../packages/genz/src/analysis/loop_copy/peel_root.zx)、[analyze.zx](../../../packages/genz/src/analysis/loop_copy/analyze.zx)、[collect_body.zx](../../../packages/genz/src/analysis/loop_copy/collect_body.zx)、[inspect_expr.zx](../../../packages/genz/src/analysis/loop_copy/inspect_expr.zx)、[inspect_call.zx](../../../packages/genz/src/analysis/loop_copy/inspect_call.zx)、[fingerprint/const.zx](../../../packages/compiler/src/backends/zig/fingerprint/const.zx)）**：
    - `analyze.zx` 一次性构造 `slotFacts`/`slotLayout`，经 `collect_body` / `inspect_expr` 传入 `inspect_call`；
    - 新增 [resolve_slot_expr.zx](../../../packages/genz/src/analysis/loop_copy/resolve_slot_expr.zx) 按 `bad_slot.value` 经 `slots/locate` 与 `levels/object_member` 精确下钻内联 `Object`/`Tuple`/展开基expr 定位真实被写入字段；
    - 新增 [peel_root.zx](../../../packages/genz/src/analysis/loop_copy/peel_root.zx) 递归剥离多层 `Field`/`TupleField`/`OptionalValue`，同时记录直连 `Reference` 的最内层 `Field` 索引以匹配 `subsequentWitness`；缓存指纹递增至 `"zxc.zig.input.v98"`。
3. **定向回归单测（[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 新增 6 步链式三目 `list.push` 零冲突回归用例与 `Object` 传参多字段精确写槽归因用例（验证归因至 `written_list` 绑定 `b` 而非首字段只读 `a`）。

## 2. 量化结果与验证证据

- **命名、格式与性能门禁（`w236-stage1`）**：
    - `FMT_AND_LINT=PASS`（19 个新增/修改 `.zx` 文件全部零错误且 `<= 240` 行）；
    - `smoke_stage1.py`（`main.json`）：**`wall=6.48s / max_rss=263 MB / bin=11.05 MB`**（`infer 1857ms, emit 3819ms, write 257ms`，`STAGE1_SMOKE=PASS`，墙钟较 `w235-stage2` `-0.14s`）。
- **4 份自举清单 `ZXC_CHECK_OWNERSHIP=1` 全仓普查对照（`w236-stage1` vs `w232` 807 基线）**：

| 清单             | 基线 (`total`) | 本波 (`total`) |    净变化 | `subsequent_ref` | `loop_capture` | `borrowed_input` |        `shared_storage` |
| ---------------- | -------------: | -------------: | --------: | ---------------: | -------------: | ---------------: | ----------------------: |
| `main.json`      |          `452` |      **`435`** | **`-17`** |     `212 -> 275` |     `19 -> 15` |       `37 -> 52` |         **`184 -> 93`** |
| `execution.json` |          `353` |      **`342`** | **`-11`** |     `165 -> 208` |       `3 -> 6` |       `38 -> 55` |         **`147 -> 73`** |
| `io.json`        |            `0` |        **`0`** |      `+0` |         `0 -> 0` |       `0 -> 0` |         `0 -> 0` |                `0 -> 0` |
| `host.json`      |            `2` |        **`2`** |      `+0` |         `0 -> 0` |       `2 -> 2` |         `0 -> 0` |                `0 -> 0` |
| **合计**         |      **`807`** |      **`779`** | **`-28`** |     `377 -> 483` |     `24 -> 23` |      `75 -> 107` | **`331 -> 166 (-50%)`** |

- 定点消零验证：`core/error_effects/materialize.zx` 冲突数 **`11 -> 0`**；`genz/printer/chunks.zx` 保持 **`0`**；`rx/path_segments/walk.zx:28` 准确归因至 `initial_text`（不再误怪只读 `in.path`）。
- **定向回归矩阵（`-Dstage0=w236-stage1 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `packages/test`：`test-ownership-contracts` **`120/120`**（含新增 2 项）、`test-loop-string-copy` / `test-map-set` 全绿、`test-stores` **`236/236`**；
    - `packages/compiler`：`29/29 steps, 380/380 tests passed`（`test-rx` **`39/39`**、`zx-frontend-tests` **`320/320`**、`zx-integration-tests` **`21/21`**）。

## 3. 下步推进

- **Wave 237（Step B Pilot 3b：消除函数调用只读字段传参误报 + 首批显式 `copy(...)` 迁移）**：
    - 重点分析剩下一大误报源——对全聚合读接口调用误标 `mutating call`（排查 `facts/retain.zx`、`uniqueness/flow/body/writes.zx`、`execution/borrow_plan.zx` 与 `held` vs `written` 判定为何将 `walk` / `retain` 等多字段结构体读/新返回链标成写槽冲突），随后对剩余真实快照点（`retain.zx`、`run.rx`、`match_return.zx`）批量迁移显式 `copy(...)`。
