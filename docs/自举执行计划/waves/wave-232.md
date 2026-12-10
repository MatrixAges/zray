# Wave 232 归档：CLI `.rx`/跨文件 `--check-ownership` 修复与自举全仓所有权冲突基线普查

- **基线提交**：`master@3266bb4c6`
- **轨道定位**：收口 `P0 Step B Pilot 3 Phase 1`（修复 CLI `zxc check --check-ownership` 对 `.rx` 入口及多文件 `import` 源码位置的定位，并在自举构建器 `packages/compiler/build/shared_generation.zig` 接入按需开关 `ZXC_CHECK_OWNERSHIP=1|strict`），完成全部 4 份自举清单（`main`/`execution`/`io`/`host`）的零遗漏所有权冲突全仓基线普查；按用户最新指令，**下一波先行执行 [zx_namespace_consolidation_plan.md](../../zx_namespace_consolidation_plan.md) Phase 1（Wave A：`zx` 命名空间收束）**，随后再凭本波全仓基线继续推进 `P0 Step B Pilot 3`。

## 1. 改动摘要

1. **CLI `.rx` 入口识别与跨文件源码归属定位（[loop_copy.zig](../../../packages/cli/src/cli/loop_copy.zig)）**：
    - 当输入路径以 `.rx` 结尾时直接走 RX 项目准备流（`rx/preparation/project.zig`），避免 `sources.readDetectingRx` 把 `.rx` 入口误当 ZX header 触发 `contract:` 报错；
    - 抽提 `resolveSource` 与 `reportProgram`，按 `Warning.function_index -> program.functions.files[idx]` 匹配 `source_list` 中的原始 `.zx`/`.rx` 源码与精确路径，不再把被调导入文件的所有权冲突行号误报到入口文件。
2. **自举生成器按需全仓所有权冲突普查钩子（[shared_generation.zig](../../../packages/compiler/build/shared_generation.zig)）**：
    - 新增私有助手 `auditOwnership`，默认关闭（`ZXC_CHECK_OWNERSHIP` 未设置或为 `0` 时零开销即时返回）；
    - 开启 `ZXC_CHECK_OWNERSHIP=1`（或 `strict` 在冲突非零时返回 `error.OwnershipConflict`）时，用 `contract.program` + `contract.types` 覆盖入口与全部导出的公开/成员函数，逐条格式化输出冲突并打印 `[ownership-audit]` 分原因汇总计数。

## 2. 验证证据与全仓基线普查结果

- **Live CLI `.rx` 与跨文件 `--check-ownership` 实测（`packages/cli/zig-out/bin/zxc`）**：
    - RX `<Loop>` 别名冲突（`main.rx` 调用 `step.zx`，`const snap = in.items; in.items.push(...)`）：精准报错 **`step.zx:17:19: error[ownership-conflict]: list.push on 'in.items' cannot consume exclusively because 'snap' is still live at line 23; ...`**（`exit=1`，无 `contract:` 误报）；
    - RX `<Loop>` 改用 `const snap = copy(in.items)`：**`exit=0`**，无警告/报错输出；
    - 跨文件 ZX 项目（`entry.zx` 导入 `helper.zx`）：精准定位到 **`helper.zx:6:17: error[ownership-conflict]: list.push on 'in' cannot consume exclusively because 'in' is still live at line 8; ...`**（`exit=1`）。
- **`zxc-bootstrap` 构建与冒烟**：
    - 沿用默认固定 `stage0`（`w231-stage2`，`.zx`/`.rx` 代码生成零改动），`packages/compiler` 重编后 `smoke_stage1.py` 实测：**`wall=7.03s / max_rss=245 MB / bin=10.97 MB`**（`infer 1900ms, emit 3914ms, write 297ms`, `STAGE1_SMOKE=PASS`）。
- **4 份自举清单全仓所有权冲突基线普查（`ZXC_CHECK_OWNERSHIP=1`）**：

| 清单             | 总冲突 (`total`) | `subsequent_ref` | `alias_binding` | `loop_capture` | `borrowed_input` | `shared_storage` | 高频操作类型（`Total = 807`）                                                                                                                     |
| ---------------- | ---------------: | ---------------: | --------------: | -------------: | ---------------: | ---------------: | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `main.json`      |        **`452`** |            `212` |             `0` |           `19` |             `37` |            `184` | `mutating call` (`295`), `list.concat` (`81`), `list.push` (`58`), `list.splice` (`11`), `list update` (`4`), `list.sort` (`2`), `list.pop` (`1`) |
| `execution.json` |        **`353`** |            `165` |             `0` |            `3` |             `38` |            `147` | `mutating call` (`301`), `list.push` (`35`), `list update` (`7`), `list.concat` (`6`), `list.pop` (`3`), `list.splice` (`1`)                      |
| `io.json`        |          **`0`** |              `0` |             `0` |            `0` |              `0` |              `0` | —                                                                                                                                                 |
| `host.json`      |          **`2`** |              `0` |             `0` |            `2` |              `0` |              `0` | `list.concat` (`1`), `mutating call` (`1`)                                                                                                        |

- **全仓聚合类别（`807` 处）与高频源文件**：
    - 类别：`mutating call=597`、`list.push=93`、`list.concat=88`、`list.splice=12`、`list update=11`、`list.pop=4`、`list.sort=2`。
    - Top 源文件：`core/error_effects/materialize.zx` (`22`)、`genz/analysis/uniqueness/function/prepare/retain.zx` (`21`)、`genz/analysis/tasks/parallel/execute/run.rx` (`21`)、`genz/analysis/uniqueness/retain/flow.zx` (`18`)、`genz/analysis/facts/retain.zx` (`16`)、`zx/frontend/parser/expressions/grammar/match_return.zx` (`14`)、`genz/analysis/uniqueness/function/result/retain.zx` (`13`)。
    - 典型可疑误报特征：`retain.zx` 系列 `subsequent_ref`/`shared_storage` 及 `materialize.zx` 链式 `s1 = s0.push(...)[0]` 需要先在 `loop_copy`/`uniqueness` 核对字段投影、`match`/`if` 互斥分支与纯只读引用识别，再批量显式 `copy(...)` 迁移剩余真实快照点。

## 3. 下步推进

- **Wave 233（按用户最新优先排期）**：执行 [zx_namespace_consolidation_plan.md](../../zx_namespace_consolidation_plan.md) **Phase 1（Wave A）** —— 结构化 AST `function_noinline` 与通用 `runtime_ref`，将 Tier 1 顶层运行时原语收束进 `pub const zx = struct { ... };`，同步 3 处预计算 AST 节点数、`type_shards` 种子、`fingerprint` 版本号及测试断言并验证三阶段按位不动点；完成后视需要推进 Phase 2（`Request.zx`/`Adapter.zx`），再续做 `P0 Step B Pilot 3`。
