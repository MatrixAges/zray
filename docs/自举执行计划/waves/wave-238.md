# Wave 238 归档：P0 严格无标注生命周期模型 Step B Pilot 3c（只读 `.splice` 转零拷贝 `.slice` 与共享空列表解耦）

- **基线提交**：`master@18fd6f24e`（沿用已晋升之 `w235-stage2` 引导器，Tier 1 快验、`PROD_ZIG NET=0`）
- **轨道定位**：推进 **P0 严格无标注生命周期模型 Step B Pilot 3c**（同步完成 [behavior_health_diagnosis.md](../../behavior_health_diagnosis.md) 中的缓存瘦身与 [perf_rss_100x_diagnosis.md](../../perf_rss_100x_diagnosis.md) 第五节 W235–W238 台账补齐）—— 定位到前序 `675` 冲突中大量 `mutating call on '*source'` / `'in.context'` 源自核心只读读取链（以 [source/text.zx](../../../packages/compiler/src/zx/analysis/semantic/resolving/source/text.zx) 为首）误用会就地修改接收者的 `.splice(..., [])[1]` 切片，将其与同类只读切片共 9 处切回零拷贝 `.slice(start, end)`，并解耦 2 处共享空列表状态。

## 1. 改动摘要

1. **9 个模块只读 `.splice(..., [])[1]` 切换为零拷贝 `.slice(...)`**：
    - [source/text.zx](../../../packages/compiler/src/zx/analysis/semantic/resolving/source/text.zx)：`in.source.slice(in.span.start, in.span.end)`（直接解除全前端 `readName` / `node` / `find` 对 `in.source` / `in.context` / `source` 的写污染）；
    - [construction/hints.zx](../../../packages/compiler/src/rx/analysis/inference/construction/hints.zx)：`source.slice(span.start, span.end)`；
    - [value/decode.zx](../../../packages/compiler/src/rx/syntax/document/value/decode.zx)：`source.slice(part.span.start, part.span.end)`；
    - [body/header.zx](../../../packages/compiler/src/rx/analysis/project/history/body/header.zx)：`earlier.slice(0, length)` 与 `current.slice(0, length)`；
    - [objects/split_path.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/objects/split_path.zx)：直接 `state.raw.slice(left.index, right.index)`（同步移除冗余 `text: in` 状态字段及重复 `bytes.fromText`）；
    - [control_table/append/copy.zx](../../../packages/core/src/control_table/append/copy.zx)：5 处控制流子数组读取改为 `in.source.*.slice(first, first + count)` / `first + return_input`；
    - [resolving/tagged_union.zx](../../../packages/compiler/src/zx/analysis/semantic/resolving/tagged_union.zx)：3 处 scratch 切片读取改为 `.slice(...)`；
    - [resolving/finish.zx](../../../packages/compiler/src/zx/analysis/semantic/resolving/finish.zx)：2 处 scratch 切片读取改为 `.slice(...)`；
    - [resolving/object.zx](../../../packages/compiler/src/zx/analysis/semantic/resolving/object.zx)：`state.scratch.names.slice(head.fields, state.scratch.names.length)`。
2. **2 个模块共享空列表初始化解耦**：
    - [native_names/step.zx](../../../packages/compiler/src/zx/modules/native_names/step.zx)：以独立 `empty_nodes: u64[] = []` 与 `empty_enumerations: bool[] = []` 替换 `state.work.*.splice(0, 0, [])[1]`；
    - [program/control/write/table.zx](../../../packages/compiler/src/rx/analysis/program/control/write/table.zx)：以显式类型化字面量 `const init_state: Table & { index: u64 } = { ... }` 替换跨 12 个字段共享的 `empty_u32` / `empty_opt` / `empty_bool` / `empty_kind`。
3. **运维收口与台账同步**：
    - 精简 [.zig-cache/.cleanup-keep](../../../.zig-cache/.cleanup-keep)（仅保留已晋升的 `w235-stage2`）并执行 `scripts/clean_build_artifacts.py --apply`，回收过期构建与测试缓存释放 **`+29.12 GiB`**；
    - 将 **Wave 235–238** 实测行补齐写入 [docs/perf_rss_100x_diagnosis.md](../../perf_rss_100x_diagnosis.md) 第五节汇总表。

## 2. 量化结果与验证证据

- **格式、Lint 与性能红线（`w238-stage1`）**：
    - `FMT_AND_LINT=PASS`（11 个修改 `.zx` 文件零错误，全部 `<= 215` 行；`PROD_ZIG NET=0`、`EFF_RX_ZX=-24`）；
    - `smoke_stage1.py`（`main.json`）：**`wall=7.63s / max_rss=260 MB / bin=11.05 MB`**（首跑含新二进制 AMFI `execve` 扫描，编译器前端内部 `infer 1893ms + emit 3823ms + write 261ms = 5,977 ms` 较 `w237-stage1` `5,983 ms` 持平微降，`STAGE1_SMOKE=PASS`）。
- **4 份自举清单 `ZXC_CHECK_OWNERSHIP=1` 全仓普查对照（`w238-stage1` vs `w237` `675` 与 `w232` `807` 基线）**：

| 清单             | W232 (`total`) | W237 (`total`) | 本波 (`total`) |   本波净减 | `subsequent_ref` | `loop_capture` | `borrowed_input` | `shared_storage` |
| ---------------- | -------------: | -------------: | -------------: | ---------: | ---------------: | -------------: | ---------------: | ---------------: |
| `main.json`      |          `452` |          `344` |      **`178`** | **`-166`** |      `206 -> 91` |      `15 -> 5` |       `51 -> 28` |       `72 -> 54` |
| `execution.json` |          `353` |          `329` |      **`328`** |   **`-1`** |     `198 -> 198` |       `6 -> 5` |       `54 -> 54` |       `71 -> 71` |
| `io.json`        |            `0` |            `0` |        **`0`** |       `+0` |         `0 -> 0` |       `0 -> 0` |         `0 -> 0` |         `0 -> 0` |
| `host.json`      |            `2` |            `2` |        **`2`** |       `+0` |         `0 -> 0` |       `2 -> 2` |         `0 -> 0` |         `0 -> 0` |
| **合计**         |      **`807`** |      **`675`** |      **`508`** | **`-167`** |     `404 -> 289` |     `23 -> 12` |      `105 -> 82` |     `143 -> 125` |

- 定点清零：本波清除 **`in.source` (`55 -> 0`)**、**`source` (`23 -> 0`)**、**`in.context` (`14 -> 0`)**、**`current.source` (`9 -> 0`)**、**`work.source` (`9 -> 0`)** 等跨文件写污染误报，全仓 `list.splice` 剩余由 `12 -> 2`；`text.zx`、`hints.zx`、`decode.zx`、`header.zx`、`split_path.zx`、`copy.zx`、`native_names/step.zx` 等 7 个文件已归 `0` 冲突，`hints/direct.zx` (`8 -> 0`)、`projections/special.zx` (`7 -> 0`)、`calls/dispatch.zx` (`5 -> 0`)、`traversal/dispatch.zx` (`5 -> 0`) 随之全部归零（其余 4 个编辑文件剩余 `tagged_union.zx` `1`、`finish.zx` `2`、`object.zx` `2`、`table.zx` `5`）。
- 当前剩余 Top 15 热点：`genz/analysis/tasks/parallel/execute/run.rx` (`21`)、`zx/analysis/semantic/normalizing/normalize_recursive.zx` (`10`)、`core/ir/fingerprint/block.zx` (`8`)、`verification/execution/engine/pool/default_val.zx` (`8`)、`verification/execution/engine/pool/skolem.zx` (`7`)、`rx/analysis/program/control/write/table.zx` (`5`)、`genz/analysis/collections/update/choice.zx` (`5`)、`genz/analysis/store/state/build.rx` (`5`)、`genz/analysis/expressions/read/evaluate.zx` (`5`)、`genz/analysis/tasks/parallel/execute/object_run.rx` (`5`)、`genz/analysis/statements/traversal/execute/next_action.rx` (`5`)、`genz/analysis/map_runtime/declarations/ast/wrapper.zx` (`4`)、`genz/analysis/arena_runtime/declarations/ast/wrapper.zx` (`4`)、`rx/path_segments/normalize.zx` (`4`)、`zx/analysis/semantic/construct_type.rx` (`4`)；高频 `(op, target)` 前列为 `mutating call '$in'` (`52`)、`list.push 'values'` (`14`)、`mutating call '$in.source'` (`14`)、`mutating call 'list.writer'` (`10`)、`mutating call 'in'` (`9`)、`mutating call 's.pool'` (`8`)、`mutating call 'f.env'` (`8`)、`mutating call '$in.writer'` (`8`)。
- **定向回归与门禁（`-Dstage0=w238-stage1 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `packages/compiler`：`29/29 steps, 380/380 tests passed`（`test-rx` **`39/39`**、`zx-frontend-tests` **`320/320`**、`zx-integration-tests` **`21/21`**）；
    - `packages/test`：`30/30 steps, 356/356 tests passed`（`test-stores` **`236/236`**、`test-ownership-contracts` **`120/120`**）；
    - `packages/cli`：`99/99 steps, 35/35 tests passed`（`zx-runtime-tests` **`31/31`**、`zx-store-tests` **`4/4`**）；
    - `REPO_RULES=PASS`、`AUDIT=PASS`（`bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `ptrCast=+0`, `extra_wt=0`, `serve_procs=0`, `zig_procs=0`）。

## 3. 下步推进

- **Wave 239（Step B Pilot 3d）**：优先分诊 Top 1 热点 `genz/analysis/tasks/parallel/execute/run.rx` (`21`) 与 `mutating call '$in'` (`52`) / `'$in.source'` (`14`) / `'list.writer'` (`10`) 究竟为何 `execution.json` 仍占 `328/508` 冲突，结合 `normalize_recursive.zx` (`10`)、`fingerprint/block.zx` (`8`)、`default_val.zx` (`8`)、`skolem.zx` (`7`) 继续精准收紧误报或显式 `copy(...)` 迁移，加速把全仓冲突压向 `0`。
