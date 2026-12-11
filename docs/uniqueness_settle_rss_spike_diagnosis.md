# uniqueness `Settle` 单函数体瞬时 RSS 尖峰诊断（`main.json` 241 → ~300 MB）

> **状态**：根因已定位到触发源码形态与编译器阶段，整改待排期（见 [终局自举任务清单](todos_self_hosted.md) “P0 后续性能专项”）。
> **结论一句话**：编译器二进制本身没有回退。`main.json` 峰值 RSS 抬升约 55 MB，是因为 E5 换行改动给 `packages/lint/src/layout/scan.zx` 加了一种分支写法，它在 `genz` uniqueness `Settle`（`05c1`）分析单个函数体时触发了超线性的瞬时工作集。这是分析器的可扩展性缺陷，不是源码规模增长的正常代价。

## 1. 现象

| 区间                             | `smoke_stage1.py` `main.json` 峰值 RSS |
| :------------------------------- | :------------------------------------- |
| E5 换行落地前（`d58cf2f10`）     | `241 MB`                               |
| E5 换行落地后（`bea0c87b2`）至今 | `282–303 MB`                           |

- 之前的归因（`waves/wave-272.md` §2）：`w259-stage3` 与 `w272-stage3` 跑同一份 `main.json` 分别为 `296.1` / `296.2 MiB`，证明**二进制零回退**。但它把抬升归为“源码/图规模增长”，没有定位到具体写法。
- 疑点：E5 只新增约 150 行 ZX，却让峰值多了约 55 MB（+23%），而指令数只增加 `0.66%`，说明内存增长与工作量明显不成比例。

## 2. 定位方法

- 固定同一个二进制 `w277-stage1`，固定同一份 `main.json` 清单结构（根路径改写到 `.zig-cache/verification-tmp/rss-ab/<variant>/` 下的 `git archive HEAD` 快照，生成目录一并复制），只改动源码变体，用 `/usr/bin/time -l` + `ZXC_PROFILE=1` 测量。
- 全程只运行已构建的二进制，没有 `zig build`，经 `run_bounded.py` 串行持锁执行。脚本归档在会话 scratch 目录（`rss_ab.py`、`bisect{1..4}.sh`）。

## 3. 实测结果（同一二进制 `w277-stage1`）

| 变体              | 内容                                                                            |          峰值 RSS |
| :---------------- | :------------------------------------------------------------------------------ | ----------------: |
| `head`            | `HEAD` 原样（×3）                                                               |     `302–304 MiB` |
| `prew263`         | 只把 E5 改动的 14 个源码文件回退到 `d58cf2f10`（×3）                            | `247.5–248.1 MiB` |
| `b3_gap`          | 只保留 E5 的 `gap.zx`，其余回退                                                 |       `248.2 MiB` |
| `b1_scan`         | 只保留 E5 的 `scan.zx` + `forced_wrap.zx` + `model.zx` + `const.zx`             |       `300.1 MiB` |
| `s1_noforced`     | `HEAD` 去掉 `scan.zx` 关闭分支里的 `forcedWrap` 调用块                          |       `260.3 MiB` |
| `s2_noitems`      | `HEAD` 去掉 `scan.zx` 第 161–170 行按 `parent` 下标写三个列表的 `if/else if` 链 |       `247.7 MiB` |
| `s5_onefield`     | 该链只保留单臂、单列表写入                                                      |       `249.5 MiB` |
| `s6_rmw`          | 单臂，同一臂内读改写两个列表                                                    |       `249.2 MiB` |
| `s7_chain_noread` | 三臂 `if/else if/else`，各臂写**不同**列表，条件不读列表                        |       `285.2 MiB` |

`ZXC_PROFILE=1` 的阶段曲线（`head` 对比 `prew263`）：

- 前端、推断、`03e_compile` 完全一致（`231` 对 `228 MB`）。
- 第一轮 uniqueness `05c1_settle`：`head` 峰值从 `+231` 跳到 `+271 MB`，`prew263` 没有跳变。
- 第二轮 `05c1_settle`：`head` 到 `+299 MB`，`prew263` 只到 `+244 MB`。
- 两者在 `settle` 结束后的 `cur_rss` 几乎一样（`156` 对 `154 MB`，`191` 对 `189 MB`），说明尖峰是**单次访问内的瞬时工作集**，不是常驻增长。
- `Worker.scratch` 在每个函数体访问后都会 `reset`（`packages/genz/src/zx/uniqueness/root.zig` `runBatch`），所以尖峰来自**单个函数体**的一次 `Settle` 访问。

## 4. 根因结论

1. **触发形态**：在 19 个状态字段（其中 13 个列表）的 `loop` 体内，`if/else if/else` 多臂链的每一臂按动态下标（`current.xs[parent] = ...`）写入**不同**的循环状态列表。再叠加另一处分支内的下标写入（`forced_wraps[first]`），内存开销呈超线性叠加：
    - 单臂或单列表：约 0 MB
    - 三臂写三个不同列表：约 +37 MB
    - 再加条件读：约 +54 MB
    - 去掉另一处分支写入：约 −42 MB
2. **责任阶段**：`genz` uniqueness `Settle`（`packages/genz/src/analysis/uniqueness/flow/{body,solve}` + `function/levels`）。推测是对分支各臂的槽位或别名状态做了整份物化或组合，内存随“分支臂数 × 被写列表槽数”超线性增长。具体是哪个数据结构，需要先埋点确认（见 §5 第 1 步）。
3. **风险**：现在只是 `+55 MB`，没破红线。但即将推进的 `walk` 状态机迁移、State 重设计和全仓快捷属性改造，都会产生更多“多臂分支 + 多列表状态”的函数体，尖峰可能继续放大，并直接拖累 100x 冷构建 RSS 目标。
4. **附带发现**：把该链改写成三个顺序 `if`（`s4_flat`，语义等价）时，会误报 `ownership-conflict` `loop_capture`（`iteration_value captured from outside the enclosing loop`）。这是循环捕获判定的误报，需要单独处理。

## 5. 整改方案（独立性能波，严禁夹带功能轨道）

1. **埋点试点**：在 `ZXC_PROFILE=1` 下输出 `Settle` / `Demand` 每个函数体的 `Worker.scratch` 峰值容量 Top-N（函数体 → 函数名 → 字节数），先确认 `lint/layout/scan.zx` 是 Top-1，再定位是哪个 `flow/body` / `levels` 结构在膨胀。
2. **最小复现与回归测试**：在 `packages/test` 新增夹具：多列表状态 `loop` 加三臂分支、各臂下标写入不同列表，用 `CountingAllocator` 断言单函数体 `scratch` 峰值有界（超线性时失败）。
3. **修复分析器而不改源码**：按“生成质量缺陷修生成器”的原则，**不得**通过改写 `scan.zx` 来掩盖问题。方向是让分支各臂的状态改为稀疏或增量表示（只记录被写槽位），或者把每条语句的临时分配按语句或分支粒度回收。
4. **验收**：
    - `head` 变体回到 `≤ 250 MiB`，`smoke_stage1.py` `main.json` 3 轮峰值 `≤ 250 MB`，墙钟不劣化。
    - 6 清单所有权冲突仍为 `total=0`，生成物逐字节一致。
    - 补测 `calc` 端到端冷构建和自举冷构建的 RSS。
    - 修复 `s4_flat` 的 `loop_capture` 误报，并补正反例。
