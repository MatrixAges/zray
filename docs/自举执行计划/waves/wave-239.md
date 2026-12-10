# Wave 239 归档：P0 严格无标注生命周期模型 Step B Pilot 3d（`written` 浅写过程间流规范缓冲类型匹配）

- **基线提交**：`master@402c8bb75`（沿用已晋升之 `w235-stage2` 引导器，Tier 1 快验、`PROD_ZIG NET=0`）
- **轨道定位**：推进 **P0 严格无标注生命周期模型 Step B Pilot 3d** —— 消除 `execution.json` 占剩余冲突 **`328 / 508`（64.6%）** 的核心精度缺陷：[analyze.rx](../../../packages/genz/src/analysis/uniqueness/flow/body/analyze.rx) 中的 `written` 数据流虽以 `contents: false` 运行，但遇到函数调用时 [invocation.zx](../../../packages/genz/src/analysis/uniqueness/flow/body/invocation.zx) 直接沿用了 `contents: true` 算得的 `out_held` / `held`。因此只要辅助函数把只读内部切片（如 `u8[]`）放进外层返回容器（如 `u8[][]`），调用方后续对该外层容器的任何写入就会沿 `out_held` 反向把不兼容容器类型的只读实参（及其整个父对象如 `AstWriter`）误判为被写入。

## 1. 改动摘要

1. **浅写过程间调用规范缓冲类型匹配（[invocation.zx](../../../packages/genz/src/analysis/uniqueness/flow/body/invocation.zx)）**：
    - 在 `shallow = !in.context.contents` 路径引入 [list_type.zx](../../../packages/genz/src/analysis/uniqueness/slots/list_type.zx)：对每个命中输出槽 `in.point.slot` 与实参槽 `arg_slot`，仅当两者规范容器缓冲类型（`listType`）一致时才传播 `written` 到实参，精准阻断外层容器（`u8[][]` 等）写入向内层只读要素（`u8[]`）跨类型误染，同时对同类型缓冲穿透保持 100% 保守声音性；
    - 同步对 `shallow` 分支豁免单节点 `expanded[payload]` 折叠，避免平面回退调度的首个输出槽遮蔽同一调用的不同类型输出槽（由 [push.zx](../../../packages/genz/src/analysis/uniqueness/flow/body/push.zx) 的 `(node, slot)` 访问位图保证终止性）。
2. **缓存指纹版本与单测覆盖（[memo/disk/const.zx](../../../packages/genz/src/analysis/uniqueness/memo/disk/const.zx)、[fingerprint/const.zx](../../../packages/compiler/src/backends/zig/fingerprint/const.zx)、[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 递增唯一性分析磁盘备忘版本至 `"zxc.uniqueness.memo.v22"`、Zig 输入指纹至 `"zxc.zig.input.v99"`；
    - 在 [returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig) 新增 2 项回归单测：验证外层容器 `u8[][]` 辅助调用后继续修改不再误染内层只读 `u8[]`（`0` 冲突），且同类型 `u8[]` 缓冲穿透修改仍精确报出 `mutating_call` 冲突。

## 2. 量化结果与验证证据

- **格式、Lint 与性能红线（`w239-stage1`）**：
    - `FMT_AND_LINT=PASS`（`invocation.zx` `166` 行、零 lint 错误、`PROD_ZIG NET=0`、`EFF_RX_ZX=+34`）；
    - `smoke_stage1.py`（`main.json`）：冷二进制首跑 `wall=7.70s / max_rss=279 MB`（`1860 / 3811 / 268 ms`），暖 AMFI 重跑 **`wall=6.57s / max_rss=261 MB / bin=11.05 MB`**（`1869 / 3866 / 267 ms`，`STAGE1_SMOKE=PASS`）；
    - 冷 `execution.json`（`/usr/bin/time -l`，`w239-stage1` `--partitions 4` 空目录）：**`wall=7.43s / max_rss=334.8 MiB`**（`peak 330.5 MiB`；`infer 2462ms, emit 4383ms, write 274ms`，`emit` 较 `w235-stage2` `4461ms` 微快 `-78ms`）。
- **4 份自举清单 `ZXC_CHECK_OWNERSHIP=1` 全仓普查对照（`w239-stage1` vs `w238` `508` 与 `w232` `807` 基线）**：

| 清单             | W232 (`total`) | W238 (`total`) | 本波 (`total`) |   本波净减 | `subsequent_ref` | `loop_capture` | `borrowed_input` | `shared_storage` |
| ---------------- | -------------: | -------------: | -------------: | ---------: | ---------------: | -------------: | ---------------: | ---------------: |
| `main.json`      |          `452` |          `178` |      **`150`** |  **`-28`** |       `91 -> 72` |       `5 -> 5` |       `28 -> 24` |       `54 -> 49` |
| `execution.json` |          `353` |          `328` |      **`221`** | **`-107`** |     `198 -> 137` |       `5 -> 5` |       `54 -> 26` |       `71 -> 53` |
| `io.json`        |            `0` |            `0` |        **`0`** |       `+0` |         `0 -> 0` |       `0 -> 0` |         `0 -> 0` |         `0 -> 0` |
| `host.json`      |            `2` |            `2` |        **`2`** |       `+0` |         `0 -> 0` |       `2 -> 2` |         `0 -> 0` |         `0 -> 0` |
| **合计**         |      **`807`** |      **`508`** |      **`373`** | **`-135`** |     `289 -> 209` |     `12 -> 12` |       `82 -> 50` |     `125 -> 102` |

- 定点收敛：`execution.json` 净降 `-107`（`-32.6%`），全仓累计自 `807` 降至 **`373`**（**`-434` / `-53.8%`**）；`mutating call` 由 `430 -> 295`（`-135`），`run.rx` 由 `21 -> 7`、`store/state/build.rx` `5 -> 0`、`read/evaluate.zx` `5 -> 0`、`mutating call '$in'` `52 -> 25`、`'list.writer'` `10 -> 0`、`'$in.writer'` `8 -> 0`、`'writer'` `5 -> 0`。
- 当前剩余 Top 15 热点：`zx/analysis/semantic/normalizing/normalize_recursive.zx` (`10`)、`core/ir/fingerprint/block.zx` (`8`)、`verification/execution/engine/pool/default_val.zx` (`8`)、`verification/execution/engine/pool/skolem.zx` (`7`)、`genz/analysis/tasks/parallel/execute/run.rx` (`7`)、`rx/analysis/program/control/write/table.zx` (`5`)、`genz/analysis/collections/update/choice.zx` (`5`)、`genz/analysis/tasks/parallel/execute/object_run.rx` (`5`)、`genz/analysis/statements/traversal/execute/next_action.rx` (`5`)、`genz/analysis/map_runtime/declarations/ast/wrapper.zx` (`4`)、`genz/analysis/arena_runtime/declarations/ast/wrapper.zx` (`4`)、`zx/analysis/semantic/construct_type.rx` (`4`)、`rx/dependency_graph/reference/scan.zx` (`4`)、`zx/analysis/semantic/resolving/shell_commit.zx` (`4`)、`lint/syntax/expression_shape.zx` (`4`)。
- **定向回归与门禁（`-Dstage0=w239-stage1 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `packages/test`：`36/36 steps` 全过（`test-ownership-contracts` **`122/122`** 含新增 2 项、`test-stores` **`236/236`**、`test-map-set` **`10/10`**、`test-loop-string-copy` **`4/4`**）；
    - `packages/compiler`：`29/29 steps, 380/380 tests passed`（`test-rx` **`39/39`**、`zx-frontend-tests` **`320/320`**、`zx-integration-tests` **`21/21`**）；
    - `packages/cli`：`99/99 steps, 35/35 tests passed`（`zx-runtime-tests` **`31/31`**、`zx-store-tests` **`4/4`**）；
    - `REPO_RULES=PASS`、`AUDIT=PASS`（`bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `ptrCast=+0`, `extra_wt=0`, `serve_procs=0`, `zig_procs=0`）。

## 3. 下步推进

- **Wave 240（Step B Pilot 3e：高频热文件显式 `copy(...)` 与无共享改造批）**：
    - 普查重心已从 `.rx` 大面积误报收敛至少数明确可读 `.zx` 热点——优先治理 `normalize_recursive.zx` (`10`)、`fingerprint/block.zx` (`8`)、`pool/default_val.zx` (`8`)、`pool/skolem.zx` (`7`)、`write/table.zx` (`5`)、`wrapper.zx` x2 (`8`) 与 `run.rx` 剩余 `7` 处（排查最后 `mutating call '$in'` `25` 处属于同类型写传导还是真实独占消费缺显式 `copy(...)`）。
