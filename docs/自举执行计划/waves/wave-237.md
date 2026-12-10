# Wave 237 归档：P0 严格无标注生命周期模型 Step B Pilot 3b（高频 `retain` 显式 `copy(...)` 与首批零拷贝所有权清零）

- **基线提交**：`master@fca37eeeb`（沿用已晋升之 `w235-stage2` 引导器，Tier 1 快验、`PROD_ZIG NET=0`）
- **轨道定位**：推进 **P0 严格无标注生命周期模型 Step B Pilot 3b** —— 将全仓 6 个以“复用空切片 `empty.concat(x)[0]`”规避快照语法的 `retain*.zx` 模块统一迁移至显式 `copy(...)`，并精确消除 `init_state.zx`、`walk.zx`、`match_return.zx`、`group.zx` 与 `publish.zx` 共 5 处高危/高频所有权冲突。

## 1. 改动摘要

1. **6 个 `retain*.zx` 模块迁移至显式 `copy(...)`（[function/prepare/retain.zx](../../../packages/genz/src/analysis/uniqueness/function/prepare/retain.zx)、[retain/flow.zx](../../../packages/genz/src/analysis/uniqueness/retain/flow.zx)、[facts/retain.zx](../../../packages/genz/src/analysis/facts/retain.zx)、[function/result/retain.zx](../../../packages/genz/src/analysis/uniqueness/function/result/retain.zx)、[facts/retain_summary.zx](../../../packages/genz/src/analysis/facts/retain_summary.zx)、[renewals/retain.zx](../../../packages/genz/src/analysis/uniqueness/renewals/retain.zx)）**：
    - 移除 `words`/`flags`/`kinds`/`usages`/`ids`/`roles`/`bytes`/`slots`/`keys`/`empty_*` 等复用空切片常量及随之无用的类型导入；
    - 将全部 77 处 `<empty>.concat(x)[0]`（含 `.map(... => <empty>.concat(row)[0])`）显式改写为 `copy(x)`。
2. **5 处所有权/复用冲突精确清零**：
    - [order/walk/init_state.zx](../../../packages/genz/src/analysis/uniqueness/order/walk/init_state.zx)：删除共用 `empty_u32` / `empty_bool` / `empty_frame`，以直接单元素列表字面量 `[max_u32]`、`[zero]`、`[false]`、`[root_frame]` 初始化，同步移除无用 `Frame` 导入；
    - [rx/path_segments/walk.zx](../../../packages/compiler/src/rx/path_segments/walk.zx)：在 `in.collect && spelling != null` 分支新建独立 `ordered_text: string[] = []`，消除与前序 `text` 的存储别名；
    - [grammar/match_return.zx](../../../packages/compiler/src/zx/frontend/parser/expressions/grammar/match_return.zx)：将 `const frames = in.state.frames.push(...)[0]` 延后至 `if (close_brace)` 之后，且在 `fail(...)` 分支改传已更新之 `{ ...in.state, tree, control }`，彻底消解 `in.state.frames` / `tree.arms` / `control.scratch` 在跨表达式上的伪后继存活引用；
    - [error_effects/functions/group.zx](../../../packages/core/src/error_effects/functions/group.zx)：将返回字段 `extra: collected.names` 显式改写为 `extra: copy(collected.names)`，保证后继 `materialize` 消费端独占所有权；
    - [execution/legacy/publish.zx](../../../packages/compiler/src/zx/modules/project/execution/legacy/publish.zx)：紧随 `const claimed = claim(...)` 后无条件更新 `state.keys = claimed.index`，消除 `!binding.valid` 路径下残留之旧键索引别名。

## 2. 量化结果与验证证据

- **格式、Lint 与性能红线（`w237-stage1`）**：
    - `FMT_AND_LINT=PASS`（11 个修改 `.zx` 文件零错误，全部 `<= 203` 行；`PROD_ZIG NET=0`）；
    - `smoke_stage1.py`（`main.json`）：**`wall=6.58s / max_rss=260 MB / bin=11.03 MB`**（`infer 1872ms, emit 3835ms, write 276ms`，`STAGE1_SMOKE=PASS`，较 `w235-stage2` 墙钟 `-0.04s`）。
- **4 份自举清单 `ZXC_CHECK_OWNERSHIP=1` 全仓普查对照（`w237-stage1` vs `w236` `779` 与 `w232` `807` 基线）**：

| 清单             | W232 (`total`) | W236 (`total`) | 本波 (`total`) |   本波净减 | `subsequent_ref` | `loop_capture` | `borrowed_input` | `shared_storage` |
| ---------------- | -------------: | -------------: | -------------: | ---------: | ---------------: | -------------: | ---------------: | ---------------: |
| `main.json`      |          `452` |          `435` |      **`344`** |  **`-91`** |     `275 -> 206` |     `15 -> 15` |       `52 -> 51` |       `93 -> 72` |
| `execution.json` |          `353` |          `342` |      **`329`** |  **`-13`** |     `208 -> 198` |       `6 -> 6` |       `55 -> 54` |       `73 -> 71` |
| `io.json`        |            `0` |            `0` |        **`0`** |       `+0` |         `0 -> 0` |       `0 -> 0` |         `0 -> 0` |         `0 -> 0` |
| `host.json`      |            `2` |            `2` |        **`2`** |       `+0` |         `0 -> 0` |       `2 -> 2` |         `0 -> 0` |         `0 -> 0` |
| **合计**         |      **`807`** |      **`779`** |      **`675`** | **`-104`** |     `483 -> 404` |     `23 -> 23` |     `107 -> 105` |     `166 -> 143` |

- 定点清零：本波修改之 **全部 11 个文件** 均已核实 **`0` 冲突**（`prepare/retain.zx` `21 -> 0`、`retain/flow.zx` `18 -> 0`、`facts/retain.zx` `16 -> 0`、`match_return.zx` `14 -> 0`、`result/retain.zx` `13 -> 0`、`init_state.zx` `8 -> 0`、`facts/retain_summary.zx` `7 -> 0`、`walk.zx` `2 -> 0` 等），全仓 `list.concat` 剩余降至 `10` 处；
- 当前剩余 Top 热点：`genz/analysis/tasks/parallel/execute/run.rx` (`21`)、`zx/analysis/semantic/normalizing/normalize_recursive.zx` (`10`)、`zx/modules/native_names/step.zx` (`9`)、`zx/analysis/analyzer/expressions/hints/direct.zx` (`8`)、`verification/execution/engine/pool/default_val.zx` (`8`)、`core/ir/fingerprint/block.zx` (`8`)、`zx/analysis/analyzer/expressions/projections/special.zx` (`7`)、`verification/execution/engine/pool/skolem.zx` (`7`)。
- **定向回归矩阵（`-Dstage0=w237-stage1 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `packages/test`：`30/30 steps, 356/356 tests passed`（`test-stores` **`236/236`**、`test-ownership-contracts` **`120/120`**）；
    - `packages/compiler`：`29/29 steps, 380/380 tests passed`（`test-rx` **`39/39`**、`zx-frontend-tests` **`320/320`**、`zx-integration-tests` **`21/21`**）；
    - `packages/cli`：`99/99 steps, 35/35 tests passed`（`zx-runtime-tests` **`31/31`**、`zx-store-tests` **`4/4`**）。

## 3. 下步推进

- **Wave 238（Step B Pilot 3c：`run.rx` / `.rx` 只读字段传参互斥诊断 + `normalize_recursive` / `default_val` / `skolem` / `fingerprint/block` 收敛）**：
    - 剖析 `genz/analysis/tasks/parallel/execute/run.rx` (`21`) 与其它 `.rx` 编排文件（`object_run.rx` / `store/state/build.rx` / `next_action.rx`）中大量 `mutating call on '$in.*'` 误报究竟来自互不修改输入槽的多分支并发调用还是读槽总结过宽，随后继续推进真快显式 `copy(...)` 与无多余别名清理。
