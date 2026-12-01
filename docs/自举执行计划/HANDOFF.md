# Wave 140 自举交接单

## 当前基线

- **Wave 139**。Tier 1 增量验收与空 Stage 0 构建已通过。最新代码提交为本交接单所在提交之前紧邻的 Wave 139 提交；启动 Wave 140 前先以当前 `HEAD` 作为 `--base` 审计基线。详情见 [Wave 139 验收记录](waves/wave-139.md)。
- **固定 Stage 0**。继续沿用 `.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap`（SHA-256 `011601163d11fec70e4319cbe2761e1e92228dde2fbafad3f31e40f79d7c32ec`，登记于 `.zig-cache/.cleanup-keep`）。
- **治理实测**。生产 Zig 净变 `-2067`（`+2422 / -4489`），单文件最大净增 `+50`（`packages/cli/src/main.zig`），seed 净变 `-576`，物理删除 16 个生产 `.zig` 文件，有效 RX/ZX 净增 `+2717`。`AUDIT=PASS POW=PASS`、`unref=0`、`serve_procs=0`、受保护目录零改动；`mutable_opaque=2`（`Lowering`、`AstSink`）、`opaque=1`（`AtomicRows`）、原子读 `8`（均在 Genz）、业务 `.d.zx` `61`（含 `std` `251`）、`.store.rx` `131`（非 CLI `102`）、`void` ZX `163`（授权 `162` / 纯校验 `1` / 越界 `0`）。

## Wave 140 执行计划

| IDEA          | 本波计划                                                                                                                                                                                                                          |
| ------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 主攻 Compiler 千行核心与后端大文件，收口 Genz 可变句柄与剩余 `.zig`，按完整调用链迁入 RX/ZX/`<Store>`。                                                                                                                           |
| Data · 证据   | Wave 139 验收记录、当前 `HEAD`、固定 `wave138/stage2`、`packages/{compiler,genz,cli}` 剩余 `.zig` 行数分布及治理台账。                                                                                                            |
| Edges · 边界  | 保护 `packages/genz/src/analysis/uniqueness/atomic/`；遵守 `PROD_ZIG_NET <= -1,000`、`EFF_RX_ZX >= +1,500`、`MAX_SINGLE <= +50`、`SEED_NET <= 0`、`unref=0`、零新增越界；严格执行单入口清单隔离，禁止盲改共享图报错中的无辜文件。 |
| Answer · 验收 | 通过绝对量门禁与方向评估，完成增量 Stage 1、30 秒主清单冒烟与受影响包增量回归，更新独立波次记录后提交推送并自动接力。                                                                                                             |

### 迁移目标

1. **Compiler ZX 前端与核心分析**：主攻 `packages/compiler/src/zx/analysis/analyzer.zig`（3,186 行）与 `packages/compiler/src/zx/frontend/parser.zig`（1,368 行）中完整表达式/声明/语句分析与解析调用链，以及 `packages/compiler/src/zx/modules/project.zig`（816 行）、`packages/compiler/src/zx/ir/seed_validate.zig`（727 行）与 `packages/compiler/src/verification/root.zig`（817 行）的模块/校验阶段。
2. **Compiler RX 项目与类型推理**：拆解 `packages/compiler/src/rx/analysis/project/prepare.zig`（1,327 行）、`constraints.zig`（1,155 行）、`flow.zig`（718 行）、`rx/analysis/inference/types.zig`（1,154 行）及 `rx/analysis/flow_compile.zig`（688 行），让 RX `<Loop>`/`<Store>` 端到端接管剩余遍历与约束收束。
3. **Compiler Zig 后端与缓存发布**：推进 `packages/compiler/src/backends/zig/modules.zig`（1,272 行）、`cache.zig`（1,050 行）、`library.zig`（1,029 行）与 `output.zig`（801 行），继续物理淘汰整文件或整条后端准备/缓存流水线。
4. **Genz 唯一性与可变句柄收口**：消减 `packages/genz/src/zx/uniqueness/function.zig`（964 行）与关联状态模块，重点推进 `genz` 仅存的 2 个 `mutable_opaque`（`Lowering`、`AstSink`）及存量原子读向结构化不可变数据或 `.store.rx` 收口。
5. **CLI 宿主边界收口**：继续压缩 `packages/cli` 剩余 19 个 `.d.zx` 声明（包存储/归档/watch/构建观察周边业务流程），仅保留最小 OS/进程/网络 I/O 边界。

按职责拆分 4–6 个互斥波次切片，配置保持 `CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`。使用 Codex 前务必遵循更新后的 [RULES.md](../../skills/codex-executor/RULES.md) 与 [ORCHESTRATOR.md](../../skills/codex-executor/ORCHESTRATOR.md)。

### 评估与增量验收纪律

- **禁止不必要全量构建**：Wave 140 仍为 **Tier 1 常规快迭代波**——先以当前 `stage0`（`wave138/stage2`）和 `-Dgenerated-partitions=4` 增量编译 Stage 1 并跑 30 秒 `main.json` 冒烟，再对受影响包跑增量构建/测试（跳过 `stage2`/`stage3` 全量重编与冷基准；仅当触及 `seed` 逻辑时补跑空 Stage 0）。
- **先隔离后修复**：若构建期出现共享图 `type_mismatch` 报错，必须先通过单入口 manifest 切片定位真实失败入口（例如 `main`/`execution`/`collections`/`growth`/`host` 或 CLI 分项 manifest），严禁按报错文件列表逐一盲改无辜 `.rx`/`.zx` 文件。
- **Wave 142 是下一个 Tier 2 里程碑**：届时统一执行三阶段全 parity（`stage1 == stage2 == stage3`）、三轮冷基准、全量 10 项回归套件并刷新固定 Stage 2 引导器；若 Wave 140 提前大改性能关键路径、分配器或 Store 运行时 ABI，则提前触发 Tier 2 全验。
