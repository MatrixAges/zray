# Wave 141 自举交接单

## 当前基线

- **Wave 140**。Tier 1 增量验收与空 Stage 0 构建已通过。最新代码提交为本交接单所在提交之前紧邻的 Wave 140 提交；启动 Wave 141 前先以当前 `HEAD` 作为 `--base` 审计基线。详情见 [Wave 140 验收记录](waves/wave-140.md)。
- **固定 Stage 0**。继续沿用 `.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap`（SHA-256 `011601163d11fec70e4319cbe2761e1e92228dde2fbafad3f31e40f79d7c32ec`，登记于 `.zig-cache/.cleanup-keep`）。
- **治理实测**。生产 Zig 净变 `-1804`（`+2497 / -4301`），单文件最大净增 `+50`（`packages/cli/src/cli/watch/observation/read.zig`、`packages/compiler/src/zx/modules/compiled/initializer_registry.zig`、`packages/compiler/src/zx/modules/link/source.zig`），seed 净变 `+0`，物理删除 15 个生产 `.zig` 文件，有效 RX/ZX 净增 `+2551`。`AUDIT=PASS POW=PASS`、`unref=0`、`micro_wrap=0`、`serve_procs=0`、受保护目录零改动；`mutable_opaque=2`（`Lowering`、`AstSink`）、`opaque=1`（`AtomicRows`）、原子读 `8`（均在 Genz）、业务 `.d.zx` `55`（含 `std` `245`）、`.store.rx` `129`（非 CLI `99`）、`void` ZX `162`（授权 `161` / 纯校验 `1` / 越界 `0`）。

## Wave 141 执行计划

| IDEA          | 本波计划                                                                                                                                                                                                                                 |
| ------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 聚焦**活跃生成路径（非 seed-only）**，主攻 Compiler RX/后端/模块大图与大文件、Genz 唯一性与降低管线（含 `AstSink`/`Lowering` 收口）以及 CLI 剩余命令驱动，整文件淘汰内部 `.zig` 并继续压减 `.d.zx` 边界。                                |
| Data · 证据   | Wave 140 验收记录、当前 `HEAD`、固定 `wave138/stage2`、`packages/{compiler,genz,cli}` 剩余活跃非 seed `.zig` 行数分布及治理台账。                                                                                                        |
| Edges · 边界  | 保护 `packages/genz/src/analysis/uniqueness/atomic/`；遵守 `PROD_ZIG_NET <= -1,000`、`EFF_RX_ZX >= +1,500`、`MAX_SINGLE <= +50`、`SEED_NET <= 0`、`unref=0`、零新增越界；严禁纠缠仅用于 `stage0=""` 的纯 seed 文件，严格执行单入口隔离。 |
| Answer · 验收 | 通过绝对量门禁与方向评估，完成增量 Stage 1、30 秒主清单冒烟、受影响包增量回归与 Store/包清单校验，更新独立波次记录后提交推送并自动接力至 Wave 142（Tier 2 里程碑）。                                                                     |

### 迁移目标（聚焦活跃非 Seed 路径）

1. **Compiler RX 分析与类型推断**：直攻 `packages/compiler/src/rx/analysis/project/prepare.zig`（1,330 行）、`inference/types.zig`（1,188 行）、`project/constraints.zig`（1,154 行）、`project/flow.zig`（718 行）、`flow_compile.zig`（688 行）与 `program.zig`（624 行），消除活跃推理/约束/流准备循环中的剩余 Zig 桥接，并物理退役 `inference/{objects,nodes,bindings,scope}.zig`、`store/registry.zig`、`gateway.zig`、`project/signatures.zig` 等内部 `.zig`。
2. **Compiler Zig 后端、验证与模块管理**：推进 `packages/compiler/src/backends/zig/modules.zig`（1,199 行）、`cache.zig`（1,065 行）、`library.zig`（986 行）、`output.zig`（678 行）、`verification/root.zig`（767 行）、`library/root.zig`（598 行），以及 `packages/compiler/src/zx/modules/project.zig`（811 行）、`parse_cache.zig`（599 行）、`project/target/host.zig`（538 行）、`project/execution/{delivery/frame,body}.zig`、`link/source.zig` 等活跃管道；新增粗粒度 `.rx`/`.zx` 入口以单入口清单探活后统一在 `entries.zig` 登记。
3. **Compiler ZX 前端活跃转换与保留**：跳过纯 seed `analyzer.zig`/`parser.zig`/`seed_validate.zig`，推进 `packages/compiler/src/zx/frontend/{module_result,parse}.zig`（544 / 513 行）、`resources/root.zig`、`format_xml.zig` 与 `zx/analysis/{analyze,expression,types/resolve}.zig` 的生成模式路径。
4. **Genz 降低管线与可变句柄收口**：消减 `packages/genz/src/zx/uniqueness/program/visits.zig`（639 行）、`program/driver.zig`、`memo.zig`、`trace.zig`、`zx/types.zig`（527 行）、`zx/lower.zig`（498 行）、`zx/module/execution/frame.zig`（425 行）与 `zx/construction/publication.zig`，物理退役 `zx/{scope/reuse,module/execution/emission,function_analysis/generated,iteration_value/types,state_value/{list,ownership,element_emission},references,functions/scope}.zig`，并推进剩余 2 个 `mutable_opaque`（`Lowering`、`AstSink`）向纯值或 `.store.rx` 收口。
5. **CLI 命令驱动与宿主边界压缩**：消减 `packages/cli/src/cli/compilation/{state,emit}.zig`、`cli/rx/{load,collection,compile}.zig`、`package/store.zig`、`cli/sources.zig`、`cli/library/analyze.zig`、`cli/watch/driver/storage.zig`，进一步物理退役内部 `.zig`（`cli/sources/text` 类剩余小型模块如 `cli/project/scopes.zig`、`cli/library/{inputs,publish}.zig`、`cli/rx/store_types.zig`、`package/{manifest,project}.zig`），并将 CLI 剩余 13 个 `.d.zx` 宿主声明继续下探至仅剩最小 OS/进程/网络 I/O 边界。

按职责拆分 6–7 个互斥波次切片（如独立覆盖 `cli`、`rx`、`backends+verification+library+inputs`、`zx/modules`、`genz`、`zx/frontend+ir`、`zx/analysis+ownership`），明确要求并发 worker 对大模块直接新建/扩展 `.rx`/`.zx` 入口并用单入口探针自验后汇总 `NEW_ENTRIES`，不在 `entries.zig` 权限上卡死早停。配置保持 `CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，遵循 [RULES.md](../../skills/codex-executor/RULES.md) 与 [ORCHESTRATOR.md](../../skills/codex-executor/ORCHESTRATOR.md)。

### 评估与增量验收纪律

- **Wave 141 仍为 Tier 1 快迭代波**：先以当前 `stage0`（`wave138/stage2`）和 `-Dgenerated-partitions=4` 增量编译 Stage 1 并跑 30 秒 `main.json` 冒烟，再对受影响包跑增量构建/测试（`compiler`、`pkgs`、`cli` 及 `Stage0=""` 种子检查；若触及 Store 运行时或公开 ABI，则一并跑 `packages/test` Store 套件），跳过 `stage2`/`stage3` 全量重编与冷基准。
- **先隔离后修复**：若构建期出现共享图 `type_mismatch` 报错，必须先通过单入口 manifest 切片定位真实失败入口，严禁按报错文件列表盲改无辜 `.rx`/`.zx` 文件。
- **Wave 142 是下一个 Tier 2 里程碑**：届时统一执行清缓存 3 阶段自编译（`stage1 == stage2 == stage3`）、8 清单 + `standard_abi` 逐字节对照、3 轮交错冷 `main` 基准及全部 10 项串行回归套件，并刷新固定 Stage 2 引导器。
