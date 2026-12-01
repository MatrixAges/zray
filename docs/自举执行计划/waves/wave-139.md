# Wave 139 自举收口（Tier 1 · 已验收）

| IDEA          | 本波验收                                                                                                                                                                |
| ------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 将 Compiler、Genz 和 CLI 中已迁入 RX/ZX 的完整调用链接入正式构建，并完成收口优化、增量回归与 Codex 委托防误改规则加固。                                                 |
| Data · 证据   | Git 基线 `65456624c`、Wave 138 Stage 2、绑定版 `main.json` 清单、静态检查、`audit_wave.py` 输出及增量回归日志。                                                         |
| Edges · 边界  | 保留原有语义、ZX 借用与显式 `<Store>` 授权；受保护目录零改动；`PROD_ZIG_NET <= -1,000`、`EFF_RX_ZX >= +1,500`、`MAX_SINGLE <= +50`、`SEED_NET <= 0`、`DEL_FILES >= 2`。 |
| Answer · 验收 | 静态检查、`audit_wave.py --wave-gate --check-serve`、增量 Stage 1 与 30 秒主清单冒烟、空 Stage 0 及 Compiler/Pkgs/CLI/Store 回归全部通过。                              |

## 集成与改进

- **Compiler**：迁移并接入表达式/语句回退、类型发布、模块与资源语法、XML 格式化、`Args` 批处理、约束与控制流诊断、历史检查点、捕获源、Store 初始化与发布，以及后端生成缓存、普通库发布、分区输出树、解析缓存与外部/链接构建逻辑。移除 `function_sources_plan`、`bootstrap_partition` 与 `function_prelude` 独立入口注册，并将 `shared_state` 迁入 `execution` 清单；物理删除 7 个生产 Zig 文件。
- **Genz**：接入程序/重放索引、工作队列、流分析缓存、缓冲/迭代值转换、循环布局、构造发布、函数前奏、唯一性函数/重放与代码生成请求，物理删除 5 个生产/seed Zig 文件（含 `flow/layers/seed.zig`、`function/seed_transfer.zig`、`replay/seed.zig`、`replay/shortcut/seed.zig`、`iteration_value/conversion.zig`）。
- **CLI**：接入包命令与安装、RX 引用收集、构建观察发布、源码发现、watch、库分析及 lint 流程；通过 `package/command/host.d.zx` 保留 `createManifestExclusive` 最小文件独占边界，物理删除 `cli/build/observed.zig`、`cli/rx/references/collector.zig`、`package/command.zig` 与 `package/install.zig`。
- **单入口隔离收口**：针对 `execution.json` 与 CLI 共享图类型推断中的级联 `type_mismatch`，通过单入口 manifest 切片隔离定位（覆盖 `main`、`execution`、`collections`、`growth`、`host` 与全部 147 个 CLI 入口），回退误改无辜文件的分支后集中修复根因（显式传入 Store setter 参数、恢复 `ObservedBuild.executable` 与 `collection/walk.rx` 重置字段、补齐 `sources/discovery/run.rx` `<Store>` 声明，以及兼容值传递/指针传递 `BorrowedRequest` 视图的 `packages/lint/src/source.zig` 等 7 处 Zig 调用点）。
- **Codex 委托与构建规范优化**：更新 [RULES.md](../../../skills/codex-executor/RULES.md) 与 [ORCHESTRATOR.md](../../../skills/codex-executor/ORCHESTRATOR.md)，固化共享图 `type_mismatch` 单入口清单隔离纪律（严禁按报错盲改无辜 RX/ZX 文件）、默认增量构建验收（按改动包启用 `-Dgenerated-partitions=4` 缓存）、`zxc fmt "$f" --write` 参数顺序与 Store setter 参数规则。

## 接入与验证流程

```mermaid
flowchart LR
    Compiler["Compiler 与 Genz RX/ZX"] --> Entries["Compiler 入口清单"]
    CLI["CLI RX/ZX"] --> CLISource["CLI 源清单"]
    Entries --> Generator["自举生成器"]
    CLISource --> Generator
    Generator --> Generated["生成的 Zig 模块"]
```

```mermaid
flowchart LR
    Previous["Wave 138 Stage 2"] --> Stage1["Wave 139 增量 Stage 1"]
    Stage1 --> Smoke["30 秒主清单冒烟"]
    Stage1 --> Packages["Compiler / Pkgs / CLI / Store 增量回归"]
    Seed["空 Stage 0"] --> SeedBuild["Compiler 独立构建"]
```

## 静态与治理审计

`zig ast-check` 全数通过（`zig_ast_check_fail=0`），`git diff --check` 通过；代码收口前逐文件 `zxc fmt --write` 与 `zxc lint` 576/576 通过，收口末尾修改的 `.rx`/`.zx` 文件逐一复核格式化与 lint 通过。受保护目录 `packages/genz/src/analysis/uniqueness/atomic` 零改动。

运行 `python3 skills/codex-executor/scripts/audit_wave.py --base 65456624c --wave-gate --check-serve`：

```text
AUDIT=PASS POW=PASS GATE=wave BASE=65456624c FILES_ZIG=127
PROD_ZIG: +2422 -4489 NET=-2067 RATIO=0.5395 DEL_FILES=16
MAX_SINGLE: +50 (packages/cli/src/main.zig) CAP<=50 | SEED_NET: -576
EFF_RX_ZX: +2717 (eff +5170/-2453, raw +7836/-3604 net +4232, new_files=156, unref=0, micro_wrap=0)
GOV: ptrCast=-11(+17/-28) bad_mem=0 zig_imp=0 std_opaque=0 op_switch_warn=0 prot_empty=True diff_check=ok serve_procs=0
DELETED_PROD_ZIG(16): packages/cli/src/cli/build/observed.zig, packages/cli/src/cli/rx/references/collector.zig, packages/cli/src/package/command.zig, packages/cli/src/package/install.zig, packages/compiler/src/rx/analysis/program/capture/source.zig, packages/compiler/src/rx/analysis/project/history/columns.zig, packages/compiler/src/rx/analysis/project/mixed/history/record.zig, packages/compiler/src/zx/modules/external.zig
ADDED_PROD_ZIG(2): packages/cli/src/cli/rx/references/events.zig, packages/compiler/src/rx/analysis/project/mixed/history/checkpoints.zig
DELETED_RX(6): packages/cli/src/cli/rx/collection/finish_references.rx, packages/cli/src/package/store/cache/prepare.rx, packages/genz/src/analysis/functions/requests/execute/request.rx, packages/genz/src/analysis/module/workflow/execute/publish_request.rx, packages/genz/src/analysis/module/workflow/execute/publish_request_step.rx, packages/genz/src/analysis/uniqueness/program/driver/prepare.rx
TOP_ZIG_GAIN: packages/cli/src/main.zig(+50), packages/compiler/src/rx/analysis/project/mixed/reuse.zig(+50), packages/cli/src/cli/build/native.zig(+49), packages/cli/src/cli/rx/references/events.zig(+49), packages/compiler/src/rx/analysis/project/history.zig(+49)
TOP_ZIG_CUT : packages/compiler/src/rx/analysis/project/mixed/history/record.zig(-322), packages/genz/src/zx/uniqueness/flow.zig(-174), packages/genz/src/zx/uniqueness/replay/shortcut/seed.zig(-153), packages/cli/src/package/command.zig(-152), packages/compiler/src/rx/analysis/program/capture/source.zig(-137)
```

物理删除的全部 16 个生产 `.zig` 文件：
`packages/cli/src/cli/build/observed.zig`、`packages/cli/src/cli/rx/references/collector.zig`、`packages/cli/src/package/command.zig`、`packages/cli/src/package/install.zig`、`packages/compiler/src/rx/analysis/program/capture/source.zig`、`packages/compiler/src/rx/analysis/project/history/columns.zig`、`packages/compiler/src/rx/analysis/project/mixed/history/record.zig`、`packages/compiler/src/zx/modules/external.zig`、`packages/compiler/src/zx/modules/link/build.zig`、`packages/compiler/src/zx/modules/semantic_cache/native_artifact/host.zig`、`packages/compiler/src/zx/modules/semantic_cache/restore.zig`、`packages/genz/src/zx/iteration_value/conversion.zig`、`packages/genz/src/zx/uniqueness/flow/layers/seed.zig`、`packages/genz/src/zx/uniqueness/function/seed_transfer.zig`、`packages/genz/src/zx/uniqueness/replay/seed.zig`、`packages/genz/src/zx/uniqueness/replay/shortcut/seed.zig`。

| 治理存量                                | 实测                                                                         |
| --------------------------------------- | ---------------------------------------------------------------------------- |
| `mutable_opaque` / `opaque` / 原子读    | `2 / 1 / 8`（`mutable_opaque`：`Lowering`、`AstSink`；均在 Genz）            |
| `memory_writes` / Arena / RX `memory.*` | `0 / 0 / 0`（`packages/std` 越界接口与 `zig:*` 导入均保持 `0`）              |
| 业务 `.d.zx` 声明（含 `std` 总计）      | `60 → 61`（`250 → 251`，`cli 19 / compiler 0 / genz 6 / core 36 / std 190`） |
| RX `fn="host.*"`                        | `0 → 0`                                                                      |
| Store（其中非 CLI）                     | `129（101）→ 131（102）`                                                     |
| `void` ZX（总计：授权 / 纯校验 / 越界） | `157（156 / 1 / 0）→ 163（162 / 1 / 0）`                                     |

## 增量回归（Tier 1）

| 项目                                                              | 实测                                                                                                                                     |
| ----------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| Stage 1（Wave 138 Stage 2，ReleaseSmall 四分区，含增量刷新）      | `29/29 steps succeeded`（SHA-256 `2807b2aa10a5d70f21a6b9a4d9d89e454f0b4b7c23def23ce56a87e015398084`）                                    |
| Stage 1 30 秒主清单冒烟                                           | 退出码 `0`，墙钟 `6.05s`（`entries=339`、`files=10200`；执行于 `lint/src/source.zig` 测试兼容调整之前，调整后 Stage 1 增量复编哈希一致） |
| Compiler 空 Stage 0（`-Dstage0=`，ReleaseSafe）                   | `41/41 steps succeeded`                                                                                                                  |
| Compiler `zig build test`（ReleaseSafe 四分区，Wave 139 Stage 1） | `33/33 steps succeeded; 372/372 tests passed`（含 `lint/src/source.zig` 调整后缓存复验）                                                 |
| Pkgs `zig build`（ReleaseSafe 四分区，Wave 139 Stage 1）          | `7/7 steps succeeded`                                                                                                                    |
| CLI `zig build test`（ReleaseSafe 四分区，Wave 139 Stage 1）      | `104/104 steps succeeded; 34/34 tests passed`（含 `zx-runtime-tests 30/30` 与 Store 测试零泄漏）                                         |
| `packages/test` Store 与清单回归（ReleaseSafe，Wave 139 Stage 1） | `107/107 steps succeeded`（`test-rx-store-loop`、`test-rx-memory-state`、`test-store-reclamation`、`test-package-manifest` 全通过）      |

按增量构建原则，本波 Tier 1 跳过 Stage 2/Stage 3 全量重编、八清单三阶段对照与三轮冷基准；因删除 4 个 seed `.zig` 文件已补验空 Stage 0 构建（`41/41`）。

## 产物与交接

Wave 139 以 `65456624c` 为 Git 基线，构建环境为 Darwin arm64、Zig 0.17.1，全程显式设置 `ZXC_RESIDENT_GENERATOR=0`，验证结束已清理临时产物并确认 `serve_procs=0` 与无活跃 Codex 执行器。

Wave 140 继续沿用固定 Stage 0 `.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap`（SHA-256 `011601163d11fec70e4319cbe2761e1e92228dde2fbafad3f31e40f79d7c32ec`，登记于 `.zig-cache/.cleanup-keep`）。下一波执行安排见 [交接单](../HANDOFF.md)，下一 Tier 2 里程碑为 Wave 142。
