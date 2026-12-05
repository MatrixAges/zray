# zray 终局自举迁移任务清单（`todos_self_hosted.md`）

> **上位规范**：[自举完成标准](../rules/自举完成标准.md) · [工程执行与自举迁移方法](../WAY.md) · [分包自举计划总览](自举执行计划/README.md) · [越界写法治理清单](自举执行计划/越界写法治理清单.md)
> **启动前提**：原则上在 [todos_diagnosis.md](todos_diagnosis.md) 整改主干完成（尤其是 Stage 2 平铺值布局 + Stage 4 `Map<K,V>`/`Set<K>`/递归类型/`slice` 就绪）后全面启动；其中不依赖新特性的 `SH-Phase 1` 小包试点与 `SH-Phase 0` 清零可按需穿插。

---

## 执行协议、硬门禁与盘点基线

### 1. 执行与动态修订协议（先改 Todo 再实行）

1. **先审后改原则（强制）**：认领任意自举轨道前，必须先读对应源码、`CODEMAP.md`（如有）及分包计划。若发现某目录的 `.zig` 属于合法平台边界、文件归属交叉、拆分波次过大/过小或存在前置阻塞，**必须先修改本文件**（写明修订原因、更新轨道拆分或边界白名单，并在文末「Todo 修订记录」登记），然后再动手改代码。
2. **勾选规则**：仅当本波全部子项代码迁入 RX/ZX/`<Store>`、目标 `.zig` 物理删除或压至平台边界、通过 `audit_wave.py --wave-gate` 与验收测试后，才勾选 `[x]`（附 commit SHA 与 `PROD_ZIG_NET` / `DEL_FILES`）。
3. **单波纪律（`AGENTS.md` §4）**：每波选取前置 `[x]` 的 **2–4 条 `--owns` 正交轨道**并发派给并行执行者（遵循 AGENTS.md 当前编排配置）；单波目标 45–60 分钟、硬上限 180 分钟或 6 次上下文压缩；默认跑 **Tier 1 快验**（3–5 分钟），每 5 波执行一次 **Tier 2 全验**并刷新固定 `stage2` 引导器。

### 2. 每波必守硬门禁（`audit_wave.py --base HEAD --wave-gate --check-serve`）

- 必须返回 **`AUDIT=PASS POW=PASS`**：
    - **4 条防退化硬阻断**：`commit_fn <= 0`、`packages/{compiler,genz}/` `.store.rx <= 0`、`op_switch <= 0`、`entries.zig <= 0`；
    - **工作量与防注水**：`PROD_ZIG_NET <= -1,000`、`DELETED_PROD_ZIG >= 2`（主攻 `analyzer.zig`/`parser.zig`/`uniqueness/function.zig` 等千行核心大文件时需 `PROD_ZIG_NET <= -1,800`）、`MAX_SINGLE <= +50`（整波保留非测试 `.zig`）、`SEED_NET <= 0`、`unref=0`；
    - **严禁假自举**：严禁把 A.zig 搬运/内联到 B.zig 来刷“删文件数”，严禁退回手写 Zig 来压 `.d.zx`/`entries`/`@ptrCast`，严禁新造双向 Zig Store 操作码解释循环；四类越界写法零新增且存量净收敛。

### 3. 全仓自有生产 `.zig` 盘点基线（`HEAD master@8554b4e8d`，不含第三方 `cli/zig-pkg/`）

| 目标包         | 当前生产 `.zig` 文件 / 行数 | 核心待迁子系统（按行数降序）                                                                                                                                                                                                                                                               | 非平台 `.d.zx` / 治理现状                                                            |
| :------------- | --------------------------: | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------- |
| **`compiler`** |              176f / 42,660L | `rx/analysis`(15,280L)、`zx/modules`(9,826L)、`zx/frontend`(3,313L)、`backends/zig`(2,916L)、`zx/analysis`(2,376L)、`build`(2,042L)、`rx` 顶层(1,600L)、`resident`(1,154L)、`verification`(646L)、`library`(528L)、`inputs`(523L)、`zx/ir`(522L)、`hardware`(333L)、`syntax_adapter`(334L) | `.store.rx = 0`、`entries.zig = 26`、`*seed*.zig = 0`                                |
| **`genz`**     |               85f / 12,159L | `zx/uniqueness`(3,347L)、`zx` 核心(2,941L)、`node`(1,206L)、`zx/functions`(539L)、`zx/expressions`(502L)、`src` 根(489L)、`zx/state_value`(447L)、`zx/module`(361L)、`zx/invocation`(287L)、`zx/construction`(277L)、`zx/tasks`(232L)、其余(1,531L)                                        | `mutable_opaque = 2`、`.d.zx` 声明 `4`、`.store.rx = 0`                              |
| **`cli`**      |                48f / 8,207L | `cli/rx`(1,644L)、`cli/watch`(1,077L)、`cli/compilation`(816L)、`build`(657L)、`cli/library`(538L)、`package`(470L)、`cli/lint`(384L)、`cli/build/native`(331L)、`cli` 顶层/其他(~2,290L)                                                                                                  | `.store.rx = 29`、`.d.zx` 声明 `12`（第三方 `aro`/`translate_c` 65,230L 另列白名单） |
| **`core`**     |                38f / 6,611L | `src` 根(`columns`/`ir`/`syntax` 等 1,884L)、`memory`(1,465L)、`expression_table`(832L)、`control_table`(543L)、`function_table`(465L)、`type_table`(437L)、`error_effects`(324L)、其余小表(638L)                                                                                          | `core/interfaces/memory/*.d.zx` `37` 声明（终局随表迁入 RX/ZX 清零）                 |
| **`dsl`**      |                13f / 1,470L | `src/{grammar,children,attributes,...}`(805L)、`src/xml`(494L)、`examples/build`(171L)                                                                                                                                                                                                     | 纯规则与 XML 库，零外部平台依赖                                                      |
| **`lint`**     |                   3f / 145L | `src/{root.zig,source.zig}`(118L)、`build.zig`(27L)                                                                                                                                                                                                                                        | 已清理大部分封装，仅余极薄入口与 89L `source.zig` 格式化适配器待收口                 |
| **`pkgs`**     |                   3f / 307L | `src/{root.zig,workspace.zig}`(243L)、`build.zig`(64L)                                                                                                                                                                                                                                     | `.store.rx = 1`、`.d.zx = 0`                                                         |
| **合计**       |          **366f / 72,048L** | 自有编译器与工具链全部待自举/收口范围                                                                                                                                                                                                                                                      | 非 `std` `.d.zx = 53`、`zig:* = 0`                                                   |

### 4. 终局合法保留的平台与外围边界白名单（`rules/自举完成标准.md`，不列入迁移删零）

- `packages/std`（应用标准库及 OS/TLS/HTTP/POSIX 绑定，21,549L）
- `packages/napi`（Node N-API C-ABI 宿主胶水，463L）
- `packages/cli/zig-pkg/{aro,translate_c}`（第三方 C 解析/翻译依赖库）
- `packages/core/src/{memory/arena.zig,parallel.zig,utf8.zig}`（最小 Zig 分配器/原子并发工作窃取/SIMD UTF-8 原语）
- 极薄 OS/文件系统/子进程/Zig 编译器进程调用与各包 `build.zig` 引导外壳（仅做 I/O 与进程边界，严禁夹带编译器语义）
- 外围非编译器包：`packages/{test,skills,website}`

---

## 全局依赖拓扑与阶段总览

```mermaid
flowchart TD
    D["前置: todos_diagnosis.md 核心完成 (Stage 2 + Stage 4 原语)"] --> SH0["SH0: genz 存量越界清零"]
    SH0 --> SH1["SH1 (3轨完全并行): pkgs + lint + dsl 整包清零"]
    SH0 --> SH2W1["SH2-W1: genz node/expressions/state_value"]
    SH1 --> SH4W1["SH4-W1: compiler/rx 顶层 + syntax_adapter 统一"]
    SH2W1 --> SH2W2["SH2-W2: genz uniqueness + zx核心 + frame"]
    SH2W2 --> SH2W3["SH2-W3: genz gateway/host/worker 收口"]
    SH2W3 --> SH3W1["SH3-W1 (3轨并行): zx/frontend + zx/analysis + verification/hardware/library"]
    SH3W1 --> SH3W2["SH3-W2: zx/modules cache + load"]
    SH3W2 --> SH3W3["SH3-W3: zx/modules execution + delivery + project"]
    SH4W1 --> SH4W2["SH4-W2: rx/analysis/inference 核心"]
    SH4W2 --> SH4W3["SH4-W3: rx constraints + mixed 调度"]
    SH2W3 --> SH4W4
    SH3W3 --> SH4W4["SH4-W4: backends/zig 收口"]
    SH4W3 --> SH5W1
    SH4W4 --> SH5W1["SH5-W1: core IR表全迁 + 37个 memory .d.zx 清零"]
    SH3W1 --> SH5W2["SH5-W2 (可并行): cli/rx + cli/watch + cli/compilation"]
    SH5W2 --> SH5W3["SH5-W3: cli/library/lint/package 收口"]
    SH5W1 --> SH6["SH6: build精简 + 依赖闭包终审 + 三阶段不动点"]
    SH5W3 --> SH6
```

| 阶段     | 波次     | 涉及包/目录                                                                               |  预计待消 Zig | 前置条件                             | 可并行轨数   | 推荐验收        | 状态  |
| :------- | :------- | :---------------------------------------------------------------------------------------- | ------------: | :----------------------------------- | :----------- | :-------------- | :---- |
| **SH-0** | `SH0`    | `genz` 越界清零                                                                           |      边界收口 | `todos_diagnosis` Stage 2/4 核心完成 | 1 轨         | Tier 1          | `[ ]` |
| **SH-1** | `SH1`    | `pkgs` + `lint` + `dsl` + `syntax_adapter`                                                |       ~2,500L | `SH0`（小包可提前试点）              | **3 轨并行** | Tier 1          | `[ ]` |
| **SH-2** | `SH2-W1` | `genz/{node,src,zx/{expressions,functions,state_value,...}}`                              |       ~4,500L | `SH0`                                | **3 轨并行** | Tier 1          | `[ ]` |
| **SH-2** | `SH2-W2` | `genz/zx/uniqueness` + `genz/zx` 核心 + `module/frame`                                    |       ~6,700L | `SH2-W1`                             | **3 轨并行** | Tier 2          | `[ ]` |
| **SH-2** | `SH2-W3` | `genz/{gateway,host,zx/tasks/worker}`                                                     |         ~530L | `SH2-W2`                             | 1–2 轨       | **Tier 2**      | `[ ]` |
| **SH-3** | `SH3-W1` | `compiler/zx/{frontend,analysis,ir}` + `verification` + `hardware` + `library` + `inputs` |       ~8,300L | `SH2-W3`                             | **3 轨并行** | Tier 1          | `[ ]` |
| **SH-3** | `SH3-W2` | `compiler/zx/modules/{parse_cache,semantic_cache,project/load}`                           |       ~5,000L | `SH3-W1`                             | **3 轨并行** | Tier 1          | `[ ]` |
| **SH-3** | `SH3-W3` | `compiler/zx/modules/{project/execution,delivery,project.zig}`                            |       ~4,800L | `SH3-W2`                             | 2 轨并行     | **Tier 2**      | `[ ]` |
| **SH-4** | `SH4-W1` | `compiler/rx` 顶层 + `flow_compile` + `project/{prepare,flow}`                            |       ~4,050L | `SH1` (`dsl`) + `SH2`                | 2–3 轨并行   | Tier 1          | `[ ]` |
| **SH-4** | `SH4-W2` | `compiler/rx/analysis/inference`                                                          |       ~6,500L | `SH4-W1`                             | 2–3 轨并行   | Tier 1          | `[ ]` |
| **SH-4** | `SH4-W3` | `compiler/rx/analysis/project/{constraints,mixed}` 其余                                   |       ~6,700L | `SH4-W2`                             | 2 轨并行     | Tier 1          | `[ ]` |
| **SH-4** | `SH4-W4` | `compiler/backends/zig/{modules,library,cache,output}`                                    |       ~2,916L | `SH2-W3` + `SH3-W3`                  | 2 轨并行     | **Tier 2**      | `[ ]` |
| **SH-5** | `SH5-W1` | `core` 10 张 IR 表 + 37 个 `memory/*.d.zx` 清零                                           |       ~5,500L | `SH2 + SH3 + SH4`                    | **3 轨并行** | **Tier 2**      | `[ ]` |
| **SH-5** | `SH5-W2` | `cli/{rx,watch,compilation,build/native}`                                                 |       ~3,868L | `SH3-W1`（可并行 `SH4`）             | **3 轨并行** | Tier 1          | `[ ]` |
| **SH-5** | `SH5-W3` | `cli/{library,lint,package,backend,publication,main}`                                     |       ~2,800L | `SH5-W2`                             | **3 轨并行** | Tier 1          | `[ ]` |
| **SH-6** | `SH6`    | `build/` 精简 + 依赖闭包审计 + 终局三阶段不动点                                           | ~3,000L+ 归档 | `SH5-W1` + `SH5-W3`                  | 串行收口     | **Tier 2 终审** | `[ ]` |

---

## SH-Phase 0：准入核验与存量越界逃生口清零

- [ ] **SH-Phase 0 完成**
    - [ ] **准备与 `genz` 存量越界清零（前置：[todos_diagnosis.md](todos_diagnosis.md) 核心能力落地，验收：Tier 1）**
        - 执行条件：核实 `todos_diagnosis` 中 Stage 2（平铺布局）与 Stage 4（`Map`/`Set`/`slice`）已合入并刷新引导器；单人或双轨推进。
        - [ ] **轨道 `SH0-A`：清除 `genz` 仅剩 2 处 `mutable_opaque` 与 4 处非平台 `.d.zx` 回调（OWNS: `packages/genz/src`）**
            - [ ] 迁出 `packages/genz/src/analysis/expressions/evaluate/transform.d.zx` 中的 `mutable_opaque`（1 处）至纯 ZX 值转换
            - [ ] 迁出 `packages/genz/src/ast/rows/expressions.d.zx`（`mutable_opaque` 1 处）及 `ast/rows/{write,write_values}.d.zx`、`evaluate/collections.d.zx` 的 4 个 `.d.zx` 原生声明至纯 ZX 表构建
            - [ ] 确认全仓非 `std` `mutable_opaque == 0`、`op_switch` 无回退、`audit_wave.py --wave-gate` 基线绿灯

---

## SH-Phase 1：三大轻型包整包自举清零（`pkgs` + `lint` + `dsl`）

- [ ] **SH-Phase 1 完成**
    - [ ] **Wave `SH1`（并行组：3 轨完全并行，前置：Stage 0 `[x]` / 建议在 `SH0` 后，验收：Tier 1）**
        - 执行条件：3 个包相互独立且体量小（共 ~2,500L Zig），非常适合作为大步整包 `git rm` 首战并一次跨过 `PROD_ZIG_NET <= -1,000` 与 `DELETED_PROD_ZIG >= 2`。
        - [ ] **轨道 `SH1-A`：`packages/pkgs` 业务 `.zig` 清零（OWNS: `packages/pkgs`）**
            - [ ] 将 `pkgs/src/root.zig`（194L）与 `pkgs/src/workspace.zig`（49L）中的包清单校验与依赖图调度端到端吸收至 `pkgs/src/*.rx/*.zx`，保留极薄导出入口
            - [x] 物理删除冗余业务 `.zig`（已删除 `packages/pkgs/src/workspace.zig` `-49L` 并精简 `root.zig` 与 `build/source.json` 8→3 入口，通过 `packages/pkgs` `zig build`、`test-package-lock-*` 63/63 与 `test-package-index-resources` 6/6）
        - [ ] **轨道 `SH1-B`：`packages/lint` 业务 `.zig` 清零（OWNS: `packages/lint`）**
            - [ ] 将 `lint/src/root.zig`（29L）与 `lint/src/source.zig`（89L，已由早期 607L 削减至此）中余留规则/格式化适配器迁入 `lint/src/` 纯 RX/ZX
            - [ ] 物理删除 `lint/src/` 下余留业务 `.zig`（或仅留 ≤40 行标准输入输出导出入口），跑通 `zxc lint` 全仓回归
        - [ ] **轨道 `SH1-C`：`packages/dsl` 残留旧解析器退役与 XML 语法适配器自举（OWNS: `packages/dsl`, `packages/compiler/src/{rx/syntax_adapter,zx/frontend/format_xml*}`）**
            - [x] 核实并清理已退役旧解析器遗留的无调用 `dsl/src/grammar.zig`（203L），并以纯 ZX `zx/frontend/format_xml/` 与 `xml_adapter` 替换 `zx/frontend/format_xml.zig` 中的 Zig `XmlFormatter` 与唯一 `dsl.parseXmlWith` 回退，从而整文件删除 `dsl/src/xml/{parser,attribute_location,expression}.zig`（保留 `XmlResult` 类型定义及被 `rx` 使用的 Zig `comptime` DSL 结构构建器至 `SH4-A`）
            - [ ] 合并消除 `compiler/src/rx/syntax_adapter/root.zig`（334L）重复 XML 适配胶水，与 `SH4-A` `rx/checks.zig` 自举衔接并在本包测试中验证通过

---

## SH-Phase 2：`genz` 代码生成器与唯一性分析全面自举（12,159L / 85f）

- [ ] **SH-Phase 2 完成**
    - [ ] **Wave `SH2-W1`：AST 构建与表达式/值转换层迁入 RX/ZX（并行组：3 轨并行，前置：`SH0` `[x]`，验收：Tier 1）**
        - 执行条件：3 轨按子目录严格互斥拆分，总计约 4,500L，禁止跨轨修改共享 `node.zig` 签名（如需扩展接口，先在波前单步对齐或留待 `SH2-W2`）。
        - [ ] **轨道 `SH2-A`：`genz/src/node/` 与 `render/builder` 收口（OWNS: `packages/genz/src/node`, `packages/genz/src/{render,node,builder}.zig`）**
            - [ ] 将 `node/import_payloads.zig`（396L）、`import_module.zig`（190L）、`columns.zig`（190L）等（共 1,206L）的数据构造与校验迁入纯 ZX + `ast` 生成模型
            - [ ] 收口 `render.zig`（255L）、`node.zig`（130L）、`builder.zig`（84L）中非 I/O 的声明排序/分批/块折叠逻辑至 RX/ZX，物理删除已空置的 `.zig` 子模块
        - [ ] **轨道 `SH2-B`：`genz/src/zx/{expressions,functions,statements,invocation,construction}` 迁入（OWNS: `packages/genz/src/zx/{expressions,functions,statements,invocation,construction}`）**
            - [ ] 将 `expressions/evaluate.zig`（353L 等 6f / 502L）、`functions/{body,scope,context}.zig`（5f / 539L）及 `statements/host.zig`（161L）中的降级分支与符号环境映射迁入 `genz/src/analysis/` 对应 ZX/RX
            - [ ] 将 `invocation/execute.zig`（287L）与 `construction/publication.zig`（277L）端到端吸收进纯 RX/ZX 流水线并整文件 `git rm` 上述 `.zig`
        - [ ] **轨道 `SH2-C`：`genz/src/zx/{state_value,iteration_value,value_call,transform,collections}` 迁入（OWNS: `packages/genz/src/zx/{state_value,iteration_value,value_call,transform,collections}`）**
            - [ ] 迁出 `state_value/`（6f / 447L）、`iteration_value/`（3f / 219L）、`value_call/`（2f / 185L）、`transform/execution.zig`（151L）、`collections/workflow.zig`（81L）的迭代降级与值转换逻辑至 `analysis/` RX/ZX
            - [ ] 物理删除上述子目录全部桥接 `.zig` 文件

    - [ ] **Wave `SH2-W2`：唯一性求解器与 `genz/zx` 核心层自举（并行组：3 轨并行，前置：`SH2-W1` `[x]`，验收：Tier 2）**
        - 执行条件：`SH2-W1` 落地后推进；涉及核心分析器 `uniqueness` 与 `zx/` 主干，完成后跑 Tier 2 确保生成一致性与性能无回退。
        - [ ] **轨道 `SH2-D`：`genz/src/zx/uniqueness/` 全面自举（3,347L / 18f，OWNS: `packages/genz/src/zx/uniqueness`, `packages/genz/src/analysis/uniqueness`）**
            - [ ] 将 `driver.zig`（535L）、`visits.zig`（436L）、`ahead.zig`（396L）及摘要调度逻辑迁入纯 RX/ZX 拓扑求解流水线（结合 `todos_diagnosis` §2.4 单趟 DAG 摘要后逻辑大幅简化）
            - [ ] 仅保留极薄线程派发与原子状态数组读边界（严守保护目录 `analysis/uniqueness/atomic/` 红线），物理删除其余 `uniqueness/*.zig`
        - [ ] **轨道 `SH2-E`：`genz/src/zx/` 核心层清零（2,941L / 19f，OWNS: `packages/genz/src/zx` 排除已分配子目录）**
            - [ ] 将 `expression_map.zig`（322L）、`iteration.zig`（290L）、`types.zig`（284L）、`modules.zig` 等的核心映射/循环/类型组装逻辑完全收口至 `genz/src/analysis/`
            - [ ] 物理删除整批 `zx/*.zig` 过渡宿主文件
        - [ ] **轨道 `SH2-F`：`zx/module/frame.zig` 与剩余 `zx` 外围胶水清零（~750L，OWNS: `packages/genz/src/zx/{module,iteration,function_analysis,modules}`）**
            - [ ] 端到端迁出 `zx/module/frame.zig`（361L）、`zx/iteration/frame.zig`（159L）、`zx/function_analysis/generated.zig`（136L）、`zx/modules/signature.zig`（71L）并 `git rm`

    - [ ] **Wave `SH2-W3`：`genz` 宿主边界与并发工作池收口（前置：`SH2-W2` `[x]`，验收：Tier 2 刷引导器）**
        - 执行条件：作为 `genz` 清零收尾波，完成后执行 Tier 2 3 阶段自编译（`stage2 == stage3`）并刷新固定引导器。
        - [ ] **轨道 `SH2-G`：`gateway/`、`host/` 与 `zx/tasks/worker.zig` 收口（~534L，OWNS: `packages/genz/src/{gateway,host,zx/tasks}`）**
            - [ ] 将 `gateway/{entry,root}.zig`（126L）、`host/root.zig`（176L）、`zx/tasks/worker.zig`（232L）中的代码生成决策与编排逻辑迁入 `analysis/{gateway,host}` RX/ZX
            - [ ] 验证 `genz` 仅保留最小 Zig 并发工作池与核心导出入口，执行 Tier 2 验收与引导器刷新

---

## SH-Phase 3：`compiler` 前端、语义、模块与外围子系统自举（~18,100L）

- [ ] **SH-Phase 3 完成**
    - [ ] **Wave `SH3-W1`：ZX 前端、语义分析、IR 与独立子系统全面自举（并行组：3 轨并行，前置：`SH2-W3` `[x]`，验收：Tier 1）**
        - 执行条件：3 轨 `--owns` 完全互斥，总计约 8,300L；其中 `SH3-C`（`verification` / `hardware` / `library` / `inputs`）若不触及共享签名甚至可提前穿插。
        - [ ] **轨道 `SH3-A`：`compiler/src/zx/frontend/` 彻底自举清零（3,313L / 8f，OWNS: `packages/compiler/src/zx/frontend`, `packages/compiler/src/zx/frontend.zig`）**
            - [ ] 确认 `parser.zig`（1,426L）已在 `W1c` 物理删除，继续将 `module_result.zig`（574L）、`parse.zig`（482L）及剩余词法/语法包装完全吸收至 `zx/frontend/{lexer,parser,syntax}/` RX/ZX
            - [ ] 物理删除 `zx/frontend/*.zig` 并完成自举词法语法一致性测试
        - [ ] **轨道 `SH3-B`：`compiler/src/zx/{analysis,ir,ownership}` 语义与 IR 校验自举（2,965L / 18f，OWNS: `packages/compiler/src/zx/{analysis,ir,ownership}`）**
            - [ ] 将 `zx/analysis/`（2,376L / 13f，含 `resolve.zig` 373L、`view.zig` 323L、`commit.zig` 270L）的符号解析与视图提交桥全面吸收进 `analyzer/` + `semantic/` RX/ZX
            - [ ] 将 `zx/ir/`（522L / 4f：`validate`/`function`/`input`）与 `zx/ownership/check.zig`（67L）迁入纯 ZX 校验器并 `git rm` 原 `.zig`
        - [ ] **轨道 `SH3-C`：`verification`、`backends/hardware`、`library` 与 `inputs` 业务 `.zig` 清零（2,030L+ / 12f，OWNS: `packages/compiler/src/{verification,backends/hardware,library,inputs,backends/execution_facade}`）**
            - [x] 将 `verification/execution/{terms,extended,iteration,skolem,unions,optional,call/modular}.zig`（7 个 `.zig` / 455L）与 `verification/root.zig`（703L）的 `ContractExecution`/`Expression` 往返协程循环、证据/查询组装迁入 `verification/` RX/ZX（`WalkSymbolicBlock` / `WalkSymbolicExpression` / `CallSymbolicProgram` / `VerifySymbolicProgram`），物理删除 7 个执行层 `.zig` 文件并仅留极薄求解器子进程调用与入口边界（可提前独立穿插；已减至 `verification/root.zig` 161L，Z3 31/31 + enum 74/74 + public 8/8 + resources 全过）
            - [ ] 将 `backends/hardware/root.zig`（333L）、`library/root.zig`（528L）与 `inputs/{generation,resident}.zig`（523L）迁入 RX/ZX 并 `git rm` 原业务 `.zig`

    - [ ] **Wave `SH3-W2`：`compiler/src/zx/modules/` 缓存与加载子系统自举（并行组：3 轨并行，前置：`SH3-W1` `[x]`，验收：Tier 1）**
        - 执行条件：将 9,826L（53 个 `.zig`）的 `zx/modules/` 拆为上下两波，避免单波过重失控；本波专注缓存与模块加载，总计 ~5,000L。
        - [ ] **轨道 `SH3-D`：`zx/modules/parse_cache/` 自举清零（OWNS: `packages/compiler/src/zx/modules/parse_cache*`）**
            - [ ] 将 `parse_cache.zig`（536L）及子目录序列化/命中判定逻辑迁入纯 ZX/RX（保留极薄磁盘读写），物理删除 `.zig`
        - [ ] **轨道 `SH3-E`：`zx/modules/semantic_cache/` 自举清零（OWNS: `packages/compiler/src/zx/modules/semantic_cache*`）**
            - [ ] 将 `semantic_cache/`（`codec`/`binary`/`restoring` 等，结合 `ZXCM` 8B 二进制块读原语）的规划、摘要校验与元数据重定位迁入 ZX/RX，仅留最小零拷贝字节映射边界
        - [ ] **轨道 `SH3-F`：`zx/modules/project/load/` 与来源发现自举清零（OWNS: `packages/compiler/src/zx/modules/project/load*`）**
            - [ ] 将加载协调、`host.zig` 回调与依赖拓扑构建迁入 RX `<Loop>` / `<Parallel>` + ZX 逻辑，物理删除 `load/*.zig`

    - [ ] **Wave `SH3-W3`：`compiler/src/zx/modules/` 执行、交付与项目根收口（并行组：2 轨并行，前置：`SH3-W2` `[x]`，验收：Tier 2 刷引导器）**
        - 执行条件：承接 `SH3-W2` 完成整个 `zx/modules/` 53 个 `.zig` 的清零收尾，跑通 Tier 2 验收与引导器刷新。
        - [ ] **轨道 `SH3-G`：`zx/modules/project/execution/` 与 `delivery/frame.zig` 自举清零（OWNS: `packages/compiler/src/zx/modules/project/execution`）**
            - [ ] 端到端迁出 `execution/delivery/frame.zig`（472L）、`execution/body.zig`、`execution/entry.zig` 等全部桥接 `.zig` 至已有 `execution/*.rx/*.zx`
        - [ ] **轨道 `SH3-H`：`zx/modules/project.zig`（624L）与 `zx/modules/*.zig` 根文件清零（OWNS: `packages/compiler/src/zx/modules` 排除已清零子目录）**
            - [ ] 将 `project.zig` 中的工程装配、库签名汇总、缓存键构建与导出打包全链路吸收至 RX/ZX，物理删除 `zx/modules` 剩余 `.zig` 并完成 Tier 2 验收

---

## SH-Phase 4：`compiler` RX 分析核心与 Zig 后端自举（~18,200L）

- [ ] **SH-Phase 4 完成**
    - [ ] **Wave `SH4-W1`：RX 顶层管线、`prepare` 与 `flow` 编译自举（并行组：3 轨并行，前置：`SH1-C` `[x]` + `SH2-W3` `[x]`，验收：Tier 1）**
        - 执行条件：依托 `SH1-C` 统一后的纯 ZX XML 解析与 `todos_diagnosis` §3.6 单次属性缓存，剥离 `rx` 顶层与 `prepare`/`flow` 巨型 `.zig`。
        - [ ] **轨道 `SH4-A`：`compiler/src/rx/` 顶层与 `syntax_adapter` 清零（1,600L+，OWNS: `packages/compiler/src/rx` 顶层排除 `analysis`）**
            - [ ] 将 `rx/modules.zig`（499L）、`rx/root.zig`（421L）、`rx/schema.zig` 迁入 RX/ZX 并 `git rm` 原 `.zig`（`rx/checks.zig` 275L 已整文件物理删除，薄边界收拢至 `rx/{schema,steps}.zig`）
        - [ ] **轨道 `SH4-B`：`rx/analysis/project/prepare.zig`（1,010L）与 `flow.zig`（719L）自举清零（OWNS: `packages/compiler/src/rx/analysis/project/{prepare*,flow*}`）**
            - [ ] 利用 `Map<K,V>` 与平铺列表将属性预解析、作用域图构建与控制流图降级迁入纯 ZX/RX，物理删除 `prepare.zig` 与 `flow.zig`
        - [ ] **轨道 `SH4-C`：`rx/analysis/flow_compile.zig`（716L）与 `rx/analysis/program.zig` 自举清零（OWNS: `packages/compiler/src/rx/analysis/{flow_compile*,program*}`）**
            - [ ] 将 RX 编排节点（`<Call>`/`<Loop>`/`<If>`/`<Switch>`/`<Parallel>`）到 `zx.ir` 的降级规则全面迁入 ZX/RX 并 `git rm`

    - [ ] **Wave `SH4-W2`：`compiler/src/rx/analysis/inference/` RX 类型推理核心自举（并行组：2–3 轨并行，前置：`SH4-W1` `[x]`，验收：Tier 1）**
        - 执行条件：`inference/` 含 `types.zig`（1,094L）、`object_closure/replay.zig`、`sequences.zig` 等重型模块；按 `types/unification`、`object_closure/forest`、`solve/construction` 三块正交拆轨推进。
        - [ ] **轨道 `SH4-D`：`inference/types.zig`（1,094L）与 `sequences.zig` 自举清零（OWNS: `packages/compiler/src/rx/analysis/inference/{types*,sequences*,unification}`）**
            - [ ] 将路径折半并查集状态（平铺 `UfNode[]`）与序列索引表全面迁入纯 ZX 结构与规则，物理删除 `types.zig` / `sequences.zig`
        - [ ] **轨道 `SH4-E`：`inference/object_closure/` 与 `forest/`/`index/`/`solve/` 残留 `.zig` 清零（OWNS: `packages/compiler/src/rx/analysis/inference/{object_closure,forest,index,solve,construction,selection,non_null}`）**
            - [ ] 将 `object_closure/replay.zig` 等过渡驱动吸收进纯 RX/ZX 闭包推进链并 `git rm`

    - [ ] **Wave `SH4-W3`：`rx/analysis/project/{constraints,mixed}` 与 `rx/analysis/` 剩余收口（并行组：2 轨并行，前置：`SH4-W2` `[x]`，验收：Tier 1）**
        - 执行条件：集中消灭千行大文件 `constraints.zig`（1,180L）与混合项目增量调度器 `mixed/`（`ahead`/`reuse` 等）。
        - [ ] **轨道 `SH4-F`：`rx/analysis/project/constraints.zig`（1,180L）全面自举清零（OWNS: `packages/compiler/src/rx/analysis/project/constraints*`）**
            - [ ] 迁出 Per-Variable Watchlist 延迟约束调度循环与类型求解状态机至 RX `<Loop>` + ZX（依托平铺 `T[]` 原地更新与单趟计算），`git rm constraints.zig`
        - [ ] **轨道 `SH4-G`：`rx/analysis/project/mixed/`（`ahead`/`reuse`）与 `rx/analysis/` 剩余 `.zig` 清零（OWNS: `packages/compiler/src/rx/analysis/project/{mixed,*}`）**
            - [ ] 将红绿早期截断增量复用调度、重定位表构建与并发预取协调迁入 RX/ZX 并删除剩余 `.zig`

    - [ ] **Wave `SH4-W4`：`compiler/src/backends/zig/` 代码生成后端自举（并行组：2 轨并行，前置：`SH2-W3` `[x]` + `SH3-W3` `[x]`，验收：Tier 2 刷引导器）**
        - 执行条件：`genz` 与 `zx/modules` 均已清零，此时后端 2,916L（`modules.zig` 936L、`library.zig` 884L、`cache.zig` 730L、`output.zig` 366L）可端到端退为纯 RX/ZX 编排 + 极薄并发/磁盘原语。
        - [ ] **轨道 `SH4-H`：`backends/zig/{modules,output}.zig` 自举收口（OWNS: `packages/compiler/src/backends/zig/{modules*,output*}`）**
            - [ ] 将多模块生成批次构建、传递依赖闭包收集（`regular_calls`）、64 桶类型分片写出与缓存命中决策全面吸收进 RX/ZX，删除 `modules.zig` / `output.zig` 业务逻辑
        - [ ] **轨道 `SH4-I`：`backends/zig/{library,cache}.zig` 自举收口（OWNS: `packages/compiler/src/backends/zig/{library*,cache*,library_publication}`）**
            - [ ] 将多符号原生库规划发布、`library_publication` 与 CAS 摘要路径生成逻辑迁入 RX/ZX，仅留最小并发原子 `rename` 磁盘写边界；完成 Tier 2 验收与引导器刷新

---

## SH-Phase 5：`core` IR 状态模型与 `cli` 宿主大清扫（14,818L）

- [ ] **SH-Phase 5 完成**
    - [ ] **Wave `SH5-W1`：`core` IR 表与状态模型全面自举 + 37 个 `memory/*.d.zx` 清零（并行组：3 轨并行，前置：`SH2 + SH3 + SH4` `[x]`，验收：Tier 2 刷引导器）**
        - 执行条件：此时 `genz` 与 `compiler` 已完全消费 ZX 原生值模型，终于可以安全撤除 `core` 中 10 张 Hand-Written IR Zig 表与 37 个临时 `.d.zx` 内存视图桥！
        - [ ] **轨道 `SH5-A`：`core` 核心 IR 表迁入纯 ZX（`expression_table` / `control_table` / `function_table` / `type_table`，~2,277L，OWNS: `packages/core/src/{expression_table,control_table,function_table,type_table}`）**
            - [ ] 利用 `todos_diagnosis` Stage 2 平铺连续 `T[]` 与原地更新语义，将四张主表直接建模为纯 ZX 不可变/独占列结构体（0 手写 Zig 表操作）
        - [ ] **轨道 `SH5-B`：`core` 侧表与错误效应推导迁入纯 ZX（`error_effects`/`native_module`/`signature`/`symbol`/`contract`/`store`，~962L，OWNS: `packages/core/src/{error_effects*,native_module_table,signature_table,symbol_table,contract_table,store_table}`）**
            - [x] 优先淘汰 `core/src/error_effects*.zig`（532L / 3f，经 `core_facade` `.zx` 桶直接导出已自举 `core/error_effects/analyze.zx`，在 `core/src/root.zig` 暴露惰性 `pub fn errorEffects` 供集成测试调用且不破坏 `standalone` 编译）；并迁移 `rx/analysis/inference/objects.zig` 至索引化 `SyntaxObjectSelection` 物理删除 `compiler/src/zx/frontend/object_selection.zig`（120L），清除 `rx/analysis/expression.zig` 死 AST `ValuePolicy.validateValue`
            - [ ] 待 `SH2`–`SH4` 清零后再切 `native_module`/`signature`/`symbol`/`contract`/`store` 等侧表至纯 ZX 契约类型并 `git rm` 上述 `.zig` 文件
        - [ ] **轨道 `SH5-C`：`core/src/{ir,syntax,columns}.zig` 与 `memory/*.d.zx`（37 声明）清零（OWNS: `packages/core/src`, `packages/core/interfaces`）**
            - [ ] 迁出 `columns.zig`（506L）、`ir.zig`（278L）、`syntax.zig`（258L）及 `memory/{rows,column_transfer}.zig`（856L）中为跨 Zig/ZX 表格适配而存在的桥接代码
            - [ ] 彻底清零 `core/interfaces/memory/*.d.zx` 全部 37 个临时内存表声明，仅保留白名单极薄原语（`arena.zig` / `parallel.zig` / `utf8.zig`）；跑通 Tier 2 验收

    - [ ] **Wave `SH5-W2`：`cli` 核心命令与实时构建宿主自举（并行组：3 轨并行，前置：`SH3-W1` `[x]`；可与 `SH4` 后期并行，验收：Tier 1）**
        - 执行条件：8,207L 自有 `cli` 代码中优先推进最重的 3 块核心子系统（共 3,868L），严禁触碰第三方 `cli/zig-pkg/{aro,translate_c}`。
        - [ ] **轨道 `SH5-D`：`cli/src/cli/rx/`（1,644L / 5f）与 `compilation/`（816L）自举（OWNS: `packages/cli/src/cli/{rx,compilation}`）**
            - [ ] 将 `zxc build`/`run`/`check-rx` 命令配置装配、目标三元组校验与编译状态流转迁入 RX/ZX/`<Store>`
        - [ ] **轨道 `SH5-E`：`cli/src/cli/watch/`（1,077L / 6f）事件驱动会话自举（OWNS: `packages/cli/src/cli/watch`）**
            - [ ] 将增量文件失效、会话缓存复用与重启决策全数迁入 RX/ZX/`<Store>`，仅留最小 `kqueue`/`inotify` 系统事件读取 `.d.zx`
        - [ ] **轨道 `SH5-F`：`cli/src/cli/build/native.zig`（331L）与增量产物指纹自举（OWNS: `packages/cli/src/cli/build`）**
            - [ ] 将 Zig 工具链参数构造、LRU 产物清理与指纹计算迁入 ZX，仅留子进程 `zig build-exe`/链接器调用原语

    - [ ] **Wave `SH5-W3`：`cli` 外围子命令与包管理自举收口（并行组：3 轨并行，前置：`SH5-W2` `[x]`，验收：Tier 1）**
        - 执行条件：清理 `cli` 剩余全部业务 `.zig` 并把 `cli` `.d.zx` 边界压缩至纯 OS/进程/终端原语。
        - [ ] **轨道 `SH5-G`：`cli/src/cli/library/`（538L）与 `cli/src/cli/lint/`（384L）自举清零（OWNS: `packages/cli/src/cli/{library,lint}`）**
            - [ ] 将库发布分析打包与多路径 `fmt`/`lint` 调度器迁入 RX/ZX并删除对应 `.zig`
        - [ ] **轨道 `SH5-H`：`cli/src/package/`（470L）包管理命令自举清零（OWNS: `packages/cli/src/package`）**
            - [ ] 迁出 `store.zig`/`manifest.zig`/`project.zig` 业务逻辑至 RX/ZX/`<Store>`，仅留 HTTP 下载与归档解压系统边界
        - [ ] **轨道 `SH5-I`：`cli/src/cli/{backend,publication}`, `cli/src/host/`, `main.zig` 收口（OWNS: `packages/cli/src/{cli/backend,cli/publication,host,main.zig,arguments}`）**
            - [ ] 最小化 CLI 参数入口与宿主导出，核查 `cli` `.d.zx` 仅余 OS/文件系统/子进程最小原语

---

## SH-Phase 6：构建引导器精简、依赖闭包终审与三阶段不动点验收（`rules/自举完成标准.md`）

- [ ] **SH-Phase 6 完成（终局达标）**
    - [ ] **Wave `SH6`（串行终局收口波，前置：`SH5-W1` + `SH5-W3` `[x]`，验收：**Tier 2 终局全验**）**
        - 执行条件：全仓业务迁移全部落盘后，集中清理构建引导壳、执行传递依赖闭包审计并跑通三阶段不动点全量验收。
        - [ ] **轨道 `SH6-A`：构建引导层精简与历史过渡桥清理（OWNS: `packages/compiler/build`, `packages/cli/build`, `packages/compiler/src/{root.zig,verified_compile.zig}`）**
            - [ ] 精简 `compiler/build/`（`parser`/`generate_parser`/`shared_generation`/`resident`/`partition`）与 `cli/build/` 中历史双轨适配代码，仅留 Zig `std.Build` 构建图驱动与常驻套接字 I/O 外壳
            - [ ] 审视并精简 `compiler/build/entries.zig` 入口清单至最小正交集
        - [ ] **轨道 `SH6-B`：正式编译器入口传递依赖闭包审计（`rules/自举完成标准.md`）**
            - [ ] 从编译器正式入口逐层遍历传递依赖闭包，验证全部编译器语义、词法/语法、类型、唯一性、优化、验证与代码生成 100% 源自 RX/ZX
            - [ ] 逐项登记剩余原生平台边界白名单文件、行号与平台用途；确认 `mutable_opaque == 0`、`zig:* == 0`、`*seed*.zig == 0`、越界写法 `== 0`
        - [ ] **轨道 `SH6-C`：终局三阶段自编译不动点与全量回归验收 + 文档归档**
            - [ ] 清缓存执行 `seed -> stage1 -> stage2 -> stage3`，验证 `stage2 == stage3` SHA-256 逐字节一致、全部清单 `PARITY_EXACT`
            - [ ] 跑通全仓 `packages/test` 回归矩阵、3 轮交错冷 `main.json` 基准（对比固定基线确认 Wall/CPU/RSS 达标）
            - [ ] 更新 `docs/自举执行计划/README.md`、`越界写法治理清单.md` 与 [HANDOFF.md](自举执行计划/HANDOFF.md) 登记终局自举完结报告并刷新 `.zig-cache/.cleanup-keep`

---

## Todo 修订记录（Change Log）

> 每次因发现原计划划分不合理、遗漏前置依赖、平台边界调整或技术方案变更而修改本清单时，必须先改上方 Todo 并在此登记：

| 日期       | 涉及条目                                                                           | 修订类型       | 核实依据与调整说明                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| :--------- | :--------------------------------------------------------------------------------- | :------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 2026-12-03 | 全文基线                                                                           | 初始建账       | 基于 `HEAD master@8554b4e8d` 全仓实盘统计（366 个自有生产 `.zig` / 72,048 行，排除第三方 `cli/zig-pkg/`、`std`、`napi`；`entries.zig=26`、`compiler/genz .store.rx=0`、`*seed*.zig=0`、`mutable_opaque=2`、非 `std` `.d.zx=53`）建立 6 阶段自举路线。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| 2026-12-03 | `SH3-C` `verification` 细化                                                        | 实盘增补       | 实盘盘点发现 `S3-C1` 后 `verification/execution/` 新增 7 个过渡 `.zig` 文件（`terms`/`extended`/`iteration`/`skolem`/`unions`/`optional`/`call/modular`，共 455L）且 `verification/root.zig`（703L）仍含 `ContractExecution`/`Expression` 往返协程循环；将其单列为 `SH3-C` 可提前独立穿插的自举子项（不增加 `entries.zig` 或 `.store.rx`）。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| 2026-12-04 | `SH1-C` / `SH3-C` 剩余 / `SH5-B` 实盘修正                                          | 开工前先审后改 | 逐文件实盘核查：（1）`SH3-C` 剩余 `inputs/{generation,resident}.zig`、`library/root.zig`、`backends/hardware/root.zig` 已把主体逻辑迁入 RX/ZX，现分别为 `std.Io`/内存宿主、`zx/modules` 耦合与旧硬件 `ir.Node` 二进制兼容边界，需随 `SH3-W2/W3`/`SH6-A` 推进；（2）`dsl/src/grammar.zig`（203L）为旧 Zig 解析器遗留死代码，`dsl/src/xml/{parser,attribute_location,expression}.zig` 唯一调用方仅为 `zx/frontend/format_xml.zig:177`，故修正 `SH1-C` 优先清空可独立退役的旧解析代码而将 Zig `comptime` DSL 构建器留待 `SH4-A`；（3）`core/src/error_effects*.zig`（532L / 3f）已在 `core/error_effects` 全量自举且仅剩 2 处测试调用，可经 `core_facade` 桶与 `core/src/root.zig` 惰性函数提前整批物理删除；同步将可正交切出的 `rx/checks.zig`（`SH4-A` 先行）与 `zx/frontend/object_selection.zig` 纳入近期波次。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| 2026-12-04 | `SH1-C` / `SH4-A` / `SH5-B` / `SH1-B` / `unit_meta` 阶段收口                       | 阶段收口       | 同波 3 轨收口并物理删除 10 个 `.zig`（`总 Zig 净删行=-2,164`、`单文件最大 Zig 净增=+36`、`seed Zig 净变=+0`、`AUDIT=PASS POW=PASS`）：（1）`SH5-B` 物理删除 `core/src/error_effects{,/expression,/functions}.zig`（-532L）与 `compiler/src/zx/frontend/object_selection.zig`（-120L），于 `core/src/root.zig` 暴露惰性 `errorEffects` 并切 `rx/analysis/inference/objects.zig` 至索引化 `SyntaxObjectSelection`；（2）`SH1-C` 物理删除 `dsl/src/grammar.zig`（-203L）与 `dsl/src/xml/{parser,attribute_location,expression}.zig`（-451L）并将 `format_xml.zig` 切至 `parseXml`；（3）`SH4-A` 先行物理删除 `rx/checks.zig`（-275L），并将 `backends/zig/modules.zig` `buildUnitMeta` 上收至 `backends/facade/unit_meta/`、`SH1-B` 清除 `lint/src/{root,source}.zig` 死封装（-335L）、拆分 `union_arm.zx`/`resume.zx` 使变更/新建 81 个 `.zx`/`.rx` 100% 通过 `fmt`/`lint`。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| 2026-12-04 | `SH1-A/B`、`zx/modules/artifact/type_builder` 与 `rx/mixed/{cutoff,relocate}` 先行 | 开工前先审后改 | 实盘盘点发现 `S1-B3` 落地的 `zx/modules/artifact/type_builder/*.zig`（10 文件 / 488L + `type_builder.zig` 54L，纯图可达 DFS/发射/ID 重映射）与 `rx/analysis/project/mixed/{cutoff*,relocate*}.zig`（12 文件 / 531L，纯 Blake3 接口摘要与线性重定位）均零 OS I/O 且不依赖 Stage 2/4 ABI，可直接经既有 `generated_frontend_modules_facade` 与 `generated_rx_analysis_facade` 端到端迁入纯 ZX 并整批物理删除原 `.zig`（零新增 `entries.zig`/`.store.rx`）；同期与 `SH1-A`（`pkgs/src/workspace.zig` 退役）、`SH1-B`（`lint/src/root.zig` `lint.rx` 展平器与 `format_xml.zig`/`binding_path.zig` 收口）及基线回归修复分 3 条正交轨并行推进，并在收口执行 Tier 2 三阶段不动点验证。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| 2026-12-04 | `SH1-A/B`、`type_builder` 与 `mixed/{cutoff,relocate}` 阶段收口                    | 阶段收口       | 同波 3 轨全量收口并过 Tier 2 验收（`总 Zig 净删行=-1,154`、`DEL_FILES=21`、`单文件最大 Zig 净增=+44`、`seed Zig 净变=+0`、`entries.zig=+0`、`cg_store=+0`、`AUDIT=PASS POW=PASS`）：（1）`SH1-A/B` 物理删除 `pkgs/src/workspace.zig`（`-49L`）、精简 `pkgs/src/root.zig` 与 `build/source.json`（8→3）、移除 `lint/src/root.zig` 147L `lint.rx` BFS 展平器并精简 `format_xml.zig`/`binding_path.zig`（共 `-291L`）；（2）`zx/modules/artifact/type_builder/` 24 个纯 ZX 模块经 `generated_frontend_modules_facade` 端到端替换并物理删除全部 10 个 `type_builder/*.zig`（`-444L`）；（3）`rx/analysis/project/mixed/{cutoff,relocate}/` 29 个纯 ZX 模块经 `generated_execution_rx_facade` 端到端替换并物理删除全部 10 个 `cutoff_*.zig`/`relocate_*.zig`（`-419L`）。65/65 变更 `.zx`/`.rx` 过 `fmt`/`lint`，clean 3-stage `stage1 == stage2 == stage3` 精确不动点（SHA-256 `7c2ef6b1...`）并刷清 `wave146-stage2`。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| 2026-12-04 | 基线修复与 `cli` / `rx/mixed+store` / `genz/zx` 三轨先行                           | 开工前先审后改 | 实盘盘点与复现确认三项正交推进基础：（1）`test-library-link` 两条历史失败分别源自 `zx/modules/project/target/package/admit.zx` 未在 `classify` 前优先判定 `in.duplicate`（`rejection_test`）及 `compiled` 依赖导入释放后切片所有权问题（`identity_test`），`store_paths_test.ts` 源自 `check-rx` 对同名多 `.store.rx` 注册路径漏收（与 `cli/rx`、`cli/lint`、`cli/library`、`cli/sources.zig` 同属 CLI/模块导入孤立缺陷修复 + `SH5-D/G` 先行自举轨）；（2）承接上一波 `mixed/{cutoff,relocate}` 已跑通的模式，将 `rx/analysis/project/mixed*`（~2,232L / 9f）及相邻 `rx/analysis/store*`（~1,000L / 4f）剩余纯调度、导入绑定与状态重用逻辑经既有 `generated_rx_analysis_facade` / `generated_execution_rx_facade` 吸收为纯 RX/ZX 编排并整文件删除目标 `.zig`（零改动 `source_graph`/`entries.zig`/`.store.rx`）；（3）在 `packages/genz/src/` 作用域内正交推进 `SH2-B/C/D` 独立算法与降级调度自举（严格绕开受保护目录 `analysis/uniqueness/atomic/` 与无头切片 ABI 改造 `W2a`），三轨共享零重叠 `.rx` facade 且合计满足单波删除与净删行硬门禁。                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| 2026-12-04 | 基线全绿与 `rx/mixed+store`、`genz/zx` 阶段收口                                    | 阶段收口       | 同波 3 轨合并收口并过 Tier 1 验收（`总 Zig 净删行=-1,197`、`DEL_FILES=9`、`单文件最大 Zig 净增=+40`、`seed Zig 净变=+0`、`entries.zig=+0`、`cg_store=+0`、`AUDIT=PASS POW=PASS`）：（1）修复全部 3 项历史基线债务——`zx/modules/project/target/package/admit.zx` 提前判定 `in.duplicate`（`rejection_test` 全绿）、`cli/rx/collection.zig` 持有 `file.relative` 至 `self.allocator` 消除 `store_arena` UAF 悬垂指针（`store_paths_test.ts` 16/16）、`test-library-link/imports/identity_test.zig` 适配 trivial helper 内联至 `bundle.entry.source`（`test-library-link` 全过）；（2）物理删除 `rx/analysis/project/mixed/{cutoff,relocate,imports}.zig`（`-306L`）并经既有 `execution_rx_facade` 迁出 `relocate/window.zx`、`imports/{collect_batch,step}.rx` 与 `store/prepare/{run,compile}.rx`，同步消减 `store/{initializer,registry,references}.zig` 与 `mixed/{rx,reuse,state,zx}.zig`（轨净减 `-715L`）；（3）在 `packages/genz/src/` 物理删除 `zx/uniqueness/flow/execution.zig`（`-202L`）、`zx/collections/workflow.zig`（`-81L`）、`zx/state_value/{ownership,list}.zig`（`-114L`）、`zx/uniqueness/program/cold.zig`（`-50L`）与 `zx/tagged_union.zig`（`-48L`），全部吸收进 `analysis/uniqueness/flow/solve/`、`expressions/tagged_union/`、`state/conversion/emit/`、`collections/workflow/dispatch.zx` 与 `program/{cold_revise,revisions_unchanged}.zx`（轨净减 `-482L`）。53/53 `.zx`/`.rx` 过 `fmt`/`lint`、`compiler`/`cli`/目标 `packages/test` 13 套件全过。 |
| 2026-12-04 | `genz/zx`、`rx/analysis`、`zx/{modules,ir,analysis}` 正交三轨先行                  | 开工前先审后改 | 按 `HANDOFF.md` 与 `W2a` 前置实盘核查，确定三轨严格互斥推进（零修改 `entries.zig`/`.store.rx`/`analysis/uniqueness/atomic/`）：（1）`genz` 轨优先吸收含 `.storage = .plain` 硬编码的 `zx/{value_call,transform,state_value,iteration_value,auxiliary,members,invocation,construction}` 宿主桥接，为 `W2a` 无头切片扫清障碍；（2）`rx/analysis` 轨继续端到端吸收 `store/{initializer,references,registry}.zig` 与 `project/mixed/{ahead,reuse,state,rx,zx}.zig` 至既有 `rx_analysis_facade`/`execution_rx_facade`；（3）`compiler/zx` 轨端到端吸收 `zx/modules/{parse_cache,semantic_cache/{entries,native,compiled_context,restoring/run}}.zig` 及 `zx/{ir,analysis}` 可剥离纯逻辑至既有 `frontend_modules_facade`/`execution_frontend_facade`。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| 2026-12-04 | `genz/zx`、`rx/analysis`、`zx/modules` 阶段收口与框架根因修复（`1172a5932`）       | 阶段收口       | 同波 3 轨合并收口并过 Tier 1 验收（提交 `1172a5932`，`PROD_ZIG_NET=-1,664`、`DEL_FILES=10`、`MAX_SINGLE=+23`、`SEED_NET=+0`、`EFF_RX_ZX=+876`、`op_switch=-3`、`AUDIT=PASS POW=PASS`）：（1）`genz` 迁出 `iteration_value` 稠密读取跟踪、`thread_eligible` 与公开策略查询，消除 `.storage = .plain` 并删除 4 个 `.zig`；（2）`rx/analysis` 自举 `SourceMap` 与 `outside_functions` 绑定并精简 `mixed`/`store`/`ahead`/`prepare`/`signatures`/`source_graph`；（3）`zx/modules` 自举 `ZXCM` 二进制缓存编解码与编译库上下文指纹并删除 6 个 `.zig`；（4）顺带根治 `cli/backend/source/frames` 对二进制帧/digest 误用 UTF-8 `sliceBytes` 导致的 `watch_test.ts` 间歇 `InvalidRange`，以及 `backends/zig/fingerprint/stores.zx` 未对存储类型调用 `typeKey` 导致的增量缓存未失效缺陷；33 个 `packages/test` 目标套件、`store_paths_test.ts` 16/16 与 `watch_test.ts` 多轮连测全绿。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| 2026-12-04 | `core/arena`、`genz`、`rx/analysis`、`zx/modules` 阶段收口与防卡死脚本加固         | 阶段收口       | 同波 3 轨合并收口并过 Tier 1 验收与仓库治理门禁（`PROD_ZIG_NET=-1,828`、`DEL_FILES=9`、`MAX_SINGLE=+27`、`SEED_NET=+0`、`EFF_RX_ZX=+3,066`、`new_files=66`、`unref=0`、`entries=-2`、`ptrCast=-3`、`AUDIT=PASS POW=PASS`、`REPO_RULES=PASS`）：（1）`core/src/memory/arena.zig` 实现 `resize`/`remap` 原地 `child.rawResize` 扩页并新增 `test-arena`（`ReleaseSafe` PASS）；`genz` 将 `LowerValue`（删 `zx/expressions/value.zig`）与 `adapter.zig` 实参绑定迁入 RX/ZX，删除 `gateway/entry.zig` 与 `node/span_pool.zig` 并清理死代码，同时修复 `tagged_union/emit_value.zx` 误用 `ActiveIterationType` 缺陷；（2）`rx/analysis` 从 `entries.zig` 移除 2 项独立捕获入口并合入 `rx_analysis_facade`，`flow_compile.zig` 清零 `core`/`test` 外最后 4 处 `.storage = .plain` 并精简 10 个 `rx/analysis/` 旧文件；（3）`zx/modules` 自举 `public_exports` 合并/诊断、`semantic_cache/binary` 编解码与指纹模块并物理删除 6 个 `.zig`；（4）恢复 `docs/` 历史归档文档、找回 `AGENTS.md` 防卡死硬限制与指引，新增 `scripts/run_bounded.py` 与脚本 `timeout=` 护栏（`scripts/` 23/23 单测全过）；`stage1` 30s 冒烟、`compiler`/`pkgs`/`cli`、定向 `packages/test` 套件（含 `test-arena`/`test-verification`/`test-tagged-union`/`test-expression-bindings`）、`store_paths_test.ts`（16/16）与 `watch_test.ts`（1/1）全部通过。                                                                                                                                                          |
| 2026-12-04 | `SH1-B` 行数更正与伴随 `W2a` 的正交 `rx/analysis` / `zx/modules` 先行              | 开工前先审后改 | 开工前实盘核查：（1）`packages/lint/src/{root.zig,source.zig}` 已于 Wave 145–146 缩至 `29L + 89L = 118L`（连 `build.zig` 共 `145L`），同步修订 `SH1-B` 说明；（2）配合 [todos_diagnosis.md](todos_diagnosis.md) `W2a`（`S2-A1` `ZxSlice(T)`），本波同步派发两批与 `genz`/`core`/`test` 零 `--owns` 重叠、零 `entries.zig`/`.store.rx` 变动的纯自举轨——`rx/analysis`（`flow_compile/traversal`、`store/*`、`project/mixed/*`）与 `zx/{modules,ir,ownership}`（`link/*`、`compiled/*`、`binding/*`、`nominal_origins/*`、`parse_cache`、`ir/compare/function`），并在全波收口运行 Tier 2 三阶段不动点与 `--wave-gate`。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| 2026-12-04 | `W2a` `ZxSlice(T)` + `rx/analysis` + `zx/modules` Tier 2 阶段收口                  | 阶段收口       | 同波 3 轨合并收口并过 Tier 2 三阶段自编译与仓库门禁（`总 Zig 净删行=-1,023`、`DEL_FILES=5`、`单文件最大 Zig 净增=+39`、`seed Zig 净变=+0`、`EFF_RX_ZX=+968`、`new_files=29`、`unref=0`、`ptrCast=-22`、`op_switch=-2`、`entries=+0`、`cg_store=+0`、`AUDIT=PASS POW=PASS`、`REPO_RULES=PASS`）：（1）`W2a`（`S2-A1`）全仓落地 24B 无头 `ZxSlice(T)` 与 `zxReserveExclusive`（`1.5x` + `remap`），移除 `ZxHeader`/`.storage`/`zxRetract`，保留 `stage0`/`stage1` 双布局 `comptime` 桥并修复 `uniqueness/sites/before.zx` 普通观察边父节点完成点检查；（2）`rx/analysis` 轨吸收表达式校验、控制流遍历（修复 `flow.zig` 2-slot `lengths` 指针别名）、混合项目 RX 调度与 Store 引用至既有 `rx_analysis_facade`/`execution_rx_facade`，物理删除 `expression/check.zig`、`flow_compile/traversal.zig`、`project/mixed/rx.zig`、`store/references.zig`；（3）`zx/modules` 轨吸收 `semantic_cache/compiled_context.zig` 及绑定/签名/编译上下文加载至既有前端 facade 并物理删除 `compiled_context.zig`。`stage2 == stage3` 精确不动点（SHA-256 `b5c8dd9c...`）、5 清单 `11,929/11,929` 文件逐字节一致、全量 `packages/test` Batches A–D 与 `cli` 100% 通过。                                                                                                                                                                                                                                                                                                                              |
| 2026-12-04 | Wave 151 `emit` 根因排查伴随的正交 `rx/analysis/inference` 与 `rx/` 自举先行       | 开工前先审后改 | 配合 [todos_diagnosis.md](todos_diagnosis.md) Wave 151 定位 `wave150-stage2` `emit` 退化及清理 `W2a` 旧双布局兼容桥，同步调整两条与 `core`/`genz`/`zx`/`backends` 零 `--owns` 重叠且零 `entries.zig`/`.store.rx` 变动的正交自举轨（实际源码中 `rx/analysis/inference`、`project/constraints` 与 `rx/` 顶层/流程编译具备最高自举消减空间）：（1）`rx/analysis/{inference,project/constraints}` 消除 `.PushAlignment`/`.DescribeFields`/`.Step` 乒乓与监视表规划至 `unify/`、`fields/`、`watchlist/`、`execution_facade/` RX/ZX；（2）`rx/`（排除 `inference` 与 `constraints`）吸收属性查找、环边判断、结果名节点解析、`store/initializer` 与 `gateway/limits` 至 `rx/facade` / `rx/analysis/facade` 并清除可达性死代码。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| 2026-12-04 | Wave 151 `emit` 根因定位、双布局清理与 `rx` / `inference` 自举收口                 | 阶段收口       | 同波 3 轨合并收口并通过 Tier 1 验收与仓库硬门禁（`PROD_ZIG: +401 -1429 NET=-1028 DEL_FILES=2 MAX_SINGLE=+37 SEED_NET=+0 EFF_RX_ZX=+428 new_files=11 unref=0 micro_wrap=0 ptrCast=-3 op_switch=-1 entries=+0 cg_store=+0 AUDIT=PASS POW=PASS REPO_RULES=PASS`）：（1）`rx/analysis/inference` 轨消除 `unify` 对齐与字段访问多轮乒乓，吸收 `occurs_state.zig`（`-27L`）与 `watchlist_target.zig`（`-42L`）至 `unify/`、`fields/read_view.rx`、`watchlist/{model,plan}.zx` 与 `execution_facade/` 并整文件 `git rm` 上述 2 个 `.zig`，精简 `types.zig` `-170L` 等；（2）`rx/` 轨吸收 `schema/attribute/find.zx`、`source_graph/cycle_edge.zx`、`result_name/resolve_node.zx`、`store/initializer` 与 `gateway/limits.zx`（`EFF_RX_ZX=+167`）并清理 `rx/modules.zig`（`-175L`）、`rx/root.zig`（`-40L`）等 0 调用冗余逻辑，净减 `-425L`；（3）`core`/`genz`/`zx`/`backends` 轨完成 `wave150` `emit` O(N^2) 装箱切片退化根因定位（444 处 `fromSlice(..., 0)` / 71 处循环累加，留作 Wave 152 修复），清理 `.items`/`.storage` 双布局兼容桥与 `zx`/`core`/`backends` 死导出（`-297L`）。`w151-stage1` 构建 + `smoke_stage1.py`（`16.1s`）、`core`/`pkgs` 构建及 `compiler` `test-rx` / `test` 全部通过。                                                                                                                                                                                                                                                                                |

| 2026-12-04 | Wave 152 `emit` 根治、`rx`/`zx` 正向自举与 Tier 2 里程碑收口 | 阶段收口 | 同波 3 轨合并收口并通过 Tier 2 三阶段自编译与仓库硬门禁（`PROD_ZIG: +630 -1785 NET=-1155 DEL_FILES=5 MAX_SINGLE=+26 SEED_NET=+0 EFF_RX_ZX=+1023 new_files=11 unref=0 micro_wrap=0 ptrCast=-2 op_switch=-1 entries=+0 cg_store=+0 AUDIT=PASS POW=PASS REPO_RULES=PASS`）：（1）`rx/analysis/` 物理删除 `inference/watchlist.zig`、`inference/watchlist/wake.zig` 与 `project/constraints/watchlist_run.zig`（3 文件），升级并吸收为 $O(1)$ 事件驱动纯 ZX 分桶监视表（`watchlist/{model,seed,next}.zx` + `solve/{model,start,step_watchlist}`），吸收 `enum_member.zx` 并精简 `prepare.zig`/`flow_compile.zig`/`flow.zig`/`contracts.zig`/`source_graph.zig`，同时修复 `project.zig:47` RLS 空 arena 拷贝泄漏；（2）`zx/` & `backends/zig/` 物理删除 `zx/analysis/types/index_refresh.zig` 与 `zx/modules/project/target/registry.zig`（2 文件），吸收类型索引刷新、包目标选择、`unit_meta` 融合与 `manifest_digest.zx`，精简 `output.zig`/`modules.zig`/`library.zig`/`cache.zig` 并修复 `TypeHashIndex` `index_update` 持久化漏接；（3）`genz/src/analysis/` 根治 `emit` 退化（`11.84s -> 4.19s`）并保全零分配契约（`test-type-validation` 105/105 PASS）。clean `wave152-stage2 == wave152-stage3` SHA-256 `0b2afab2...`、5 清单 `EXACT_MATCH`、全量 `packages/test` Batches A–D 与 `core`/`dsl`/`pkgs`/`compiler`/`cli` 100% PASS，刷新钉选 `wave152-stage2`。 |
| 2026-12-04 | `W2b Phase 1` 伴随 `genz/zx`、`rx/analysis` 与 `zx/modules+backends` 三轨先行 | 开工前先审后改 | 实盘确定 Wave 153 按严格 `--owns` 互斥（零新增 `entries.zig`/`.store.rx`，严禁改动 `genz/src/analysis/uniqueness/atomic/`）并行推进三条正交自举删减轨，配合 [todos_diagnosis.md](todos_diagnosis.md) `W2b Phase 1` 先行非 ABI 优化与分区桥扩容：（1）Track 1（`bridge.zig` + `packages/genz/src/`）：废除 `bridge.zig` 6 参数上限（`take0..take16` + `@call`），吸收 `zx/aggregate.zig`、`zx/iteration_value/types.zig`、`zx/expressions/regular.zig` 等纯调遣逻辑入 `genz/src/analysis/`（`execution_genz_facade`/`genz_analysis_facade`），物理删除目标 `.zig` 并大幅精简 `evaluate.zig`/`functions/body.zig`；（2）Track 2（`packages/compiler/src/rx/`）：经 `rx_analysis_facade`/`execution_rx_facade` 端到端吸收并物理删除 `program/control/writer.zig`（同步消减 1 处 `commit` + 1 处 `switch (kind)`）、`store/registry.zig` 与 `inference/bindings.zig`（兼及 `inference/objects.zig` 与 `types.zig` `Merge.step` 收敛）；（3）Track 3（`packages/compiler/src/{zx,backends,library,inputs}/`）：退役并物理删除已自举镜像的 `zx/modules/cache_retention.zig`，吸收并物理删除 `zx/modules/binding/input.zig` 与 `zx/modules/artifact/type_builder.zig`（含 `applyTypes`/`applyBindings` 与 `TypeBuilderIsolate` 合入 `ArtifactExtract`），同步吸收 `backends/zig/modules.zig` `Frame.commit` 别名追踪、`backends/zig/library.zig` 与 `zx/modules/project/execution/entry.zig` 宿主循环至既有 `execution_frontend_facade`/`execution_compiler_facade`。 |
| 2026-12-04 | Wave 153 `W2b Phase 1` + `genz`/`rx`/`zx+backends` 阶段收口 | 阶段收口 | 3 轨并行收口并严格清零纯 Zig->Zig 搬运（恢复 `iteration_value/types.zig`、`scope/reuse.zig`、`store/registry.zig`、`inference/objects.zig` 与 `bindings.zig` 帧边界），全量通过 Tier 1 分区回归与仓库硬门禁（`总 Zig 净删行=-1,099`、`DEL_FILES=5`、`单文件最大 Zig 净增=+24`、`seed Zig 净变=+0`、`EFF_RX_ZX=+1,173`、`new_files=17`、`unref=0`、`ptrCast=-3`、`commit_fn=-1`、`op_switch=+0`、`entries=+0`、`cg_store=+0`、`AUDIT=PASS POW=PASS`、`REPO_RULES=PASS`）：（1）Track 1 升级 `compiler/build/partition/bridge.zig` 至 `take0..take16` + `@call`（`+17L`），在 `packages/genz/src/` 物理删除 `zx/aggregate.zig`（`-67L`，吸收入 `tasks/parallel/execute/object_*`）与 `zx/expressions/regular.zig`（`-20L`），并精简 `evaluate.zig`（`-124L`）、`functions/body.zig`（`-89L`，合并 `Statements`/`PredicateClose` 阶段）与 `module/execution/frame.zig`（`-93L`）；（2）Track 2 在 `packages/compiler/src/rx/` 物理删除 `program/control/writer.zig`（`-168L`，`-1 commit_fn`、`-1 switch (kind)`，完整吸收至 `control/write/*.zx` 与 `statements/traversal/`）、精简 `program/statements.zig`（`-17L`）、吸收 `bindings/require.rx` 入 `inference/scope/read.rx`（移除 `RxRequireBindingValue`）并收敛 `inference/types.zig`（`-131L`，消减 `MergeAction` 分发）；（3）Track 3 在 `packages/compiler/src/{zx,backends}/` 保留被 `build/resident/files.zig` 引用的 `cache_retention.zig`，物理删除 `zx/modules/artifact/type_builder.zig`（`-113L`，合入 `ArtifactExtract`）与 `zx/modules/binding/input.zig`（`-117L`，吸收至 `binding/delivery/` 并将 `binding.zig` `-64L`、`delivery/frame.zig` `-35L`），并把 `backends/zig/modules.zig` `Frame.commit` 别名追踪（`function_sources/updates/`）与 `backends/zig/library.zig` `StoreInitializerSelection`/`Validation`（`store_initializers/workflow/`，`-83L`）迁入已有 facade。`79/79` `.zx`/`.rx` 通过 `fmt --check`/`lint`、`stage1` 冒烟（`11.4s`）、`compiler`（`ReleaseSafe -Dgenerated-partitions=4`）、`pkgs`、`cli`（`ReleaseSmall -Dgenerated-partitions=4`）、7 项 `packages/test` 与 CLI `store_paths_test`（16/16）/`watch_test` 全部通过。 |
| 2026-12-05 | Wave 154 `W2b Phase 2A` + `genz`/`rx`/`zx+backends+library` Tier 2 收口 | 阶段收口 | 3 轨并行收口并通过全量 Tier 2 三阶段自编译与仓库硬门禁（`PROD_ZIG: +813 -1867 NET=-1054 DEL_FILES=6 MAX_SINGLE=+39 SEED_NET=+0 EFF_RX_ZX=+1443 new_files=20 unref=0 micro_wrap=0 ptrCast=-9 op_switch=-1 entries=+0 cg_store=+0 AUDIT=PASS POW=PASS REPO_RULES=PASS`）：（1）`genz` 轨落地 `W2b Phase 2A`（`element_storage.zx` `.inlined`、`origin_storage.zx` 裁剪非逃逸 `zx_origin`、`Tuple`/`TupleField` & 内联元素 Place Projection，以及 `evaluate.zig refreshViews` / `scope.zig` / `collections/pop` / `construction` / `object_update` / `scope/bindings` / `bind_operand` / `value/call` `inline_object` 全路径收口），同时物理删除 `zx/expressions/exchange.zig`、`zx/functions/adapter.zig`、`zx/iteration_consumer.zig`、`zx/state.zig` 与 `zx/uniqueness/flow.zig`（5 文件，吸收至 `tasks/parallel/execute/match_*`/`value_run`、`module/workflow/execute/`、`simd/execute/`、`entry/state_entry` 与 `uniqueness/retain/flow.zx`）；（2）`rx/analysis/` 轨物理删除 `program/statements/traversal/call.zig`（`-357L`，吸收至 `calls/` 与 `linking/call/`）、吸收 `flow_compile.zig` 与 `project/flow.zig` 遍历调度并收敛 `prepare.zig`/`project/declarations/`;（3）`compiler/src/{zx,backends,library}/` 轨合并 `modules/link/artifact/bind.rx`、`modules/project/load/host.zig`、`modules/project/execution/body.zig`、`frontend/module_result.zig`、`library/root.zig` 与 `backends/zig/{library,modules,state,gateway}` 纯编排至已有 facade 并修复 `execution/entry.zig:86` `origin_arena` 泄漏。`150/150` `.zx`/`.rx` 过 `fmt --check`/`lint`，`wave154-stage2 == wave154-stage3`（SHA-256 `2f8447da...`）、5 清单 `EXACT_MATCH`、Batches A–D 及最终树回归全绿，刷新钉选 `wave154-stage2`。 |
| 2026-12-05 | Wave 155 `W2b Phase 2B-1` + `compiler/{rx,inputs,build/resident,library,backends}` Tier 2 收口 | 阶段收口 | 3 轨并行收口并通过全量 Tier 2 三阶段自编译与仓库硬门禁（`总 Zig 净删行=-1,079`、`DEL_FILES=2`、`单文件最大 Zig 净增=+12`、`seed Zig 净变=+0`、`EFF_RX_ZX=+80`、`new_files=7`、`unref=0`、`ptrCast=-3`、`entries=+0`、`cg_store=+0`、`op_switch=+0`、`commit_fn=+0`、`AUDIT=PASS POW=PASS`、`REPO_RULES=PASS`）：（1）`genz` 轨落地 `W2b Phase 2B-1`（`Kind.TaggedUnion` `.inlined`、`Operation.TaggedUnion`、无 `__zx_origin_*` `ViewType` 裁剪与 `list.zx` `[]const views[child]` 准备）；（2）`compiler/{rx,zx/modules,inputs,build/resident}` 轨物理删除 `zx/modules/cache_retention.zig` 与 `build/resident/lru.zig`（2 文件），移除 `Scope.rooted` / `Resident.exact` 等死路径并把 `generate_parser.zig` 根/接口列举与 LRU 迁移吸收入 `inputs/{module_versions,generation/request}`；（3）`compiler/src/{library,backends/zig}` 轨精简 `library/root.zig`（`-218L`）与 `backends/zig/{library,modules,cache,output}.zig`（`-459L`）至 `library/admission`、`library_publication` 与 `store_initializers/workflow`，同步修复 `library.zig:460` 与 `library.zig:564`（多 Store 初始化器循环指针捕获）。`wave155-stage2 == wave155-stage3`（SHA-256 `1dbe82ba...`）、5 清单 `12,112` 生成文件 `EXACT_MATCH`、47/47 `.zx`/`.rx` `fmt`/`lint` 及全部 34 项 `packages/test` Tier 2 目标 100% 通过，刷新钉选 `wave155-stage2`。 |
