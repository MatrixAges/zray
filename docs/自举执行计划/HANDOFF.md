# Wave 139 自举交接单

## 当前基线

- **Wave 138**。Tier 1 和空 Stage 0 验收已通过。Git `HEAD` 为 Wave 137 的 `b2e11aa8f`，Wave 138 交付在工作树。启动 Wave 139 前读取 Wave 138 的实际提交 SHA，作为下一波审计基线。见 [Wave 138 验收记录](waves/wave-138.md)。
- **固定 Stage 0**。`.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap`，SHA-256 `011601163d11fec70e4319cbe2761e1e92228dde2fbafad3f31e40f79d7c32ec`。Stage 1 与 Stage 2 二进制一致，均通过四分区主清单冒烟。
- **治理实测**。生产 Zig 净变 `-2932`，单文件最大净增 `+39`，seed 净变 `-494`，物理退役 9 个生产文件，有效 RX/ZX 净增 `+2189`。`AUDIT=PASS POW=PASS`、`unref=0`、`serve_procs=0`。

## Wave 139 执行计划

| IDEA          | 本波计划                                                                                                                              |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 按完整调用链继续将编译器分析、Genz 降级与工具链编排迁入 RX/ZX，减少手写 Zig 的职责和原生接口。                                        |
| Data · 证据   | Wave 138 波次记录、当前 Git 基线、钉选引导器、各包构建入口及审计结果。                                                                |
| Edges · 边界  | 按原调用顺序、借用与 Store 授权迁移，保护 `packages/genz/src/analysis/uniqueness/atomic/`。保持 seed 净变 ≤ 0、单文件 Zig 净增 ≤ 50。 |
| Answer · 验收 | 通过绝对量门禁与迁移方向审查，完成 Stage 1 冒烟和受影响包回归，并记入独立波次文档。                                                   |

### 迁移目标

1. **Compiler ZX 分析**。从 `packages/compiler/src/zx/analysis/analyzer.zig` 的表达式和语句分析调用链切入，追到 `parser`、类型收窄与发布。让 RX 持有阶段和诊断顺序，ZX 保留纯规则。
2. **Compiler RX 项目分析**。按依赖拆分 `rx/analysis/project/{flow,constraints,prepare}.zig` 的来源读取、约束应用和诊断组合。尽量在同一批移除已经由 RX 接管的整段调用链。
3. **Genz 唯一性与降级**。在 `packages/genz/src/zx/uniqueness/program/{driver,visits}.zig`、`memo.zig` 与 `trace.zig` 选择完整的访问、缓存和更新过程。另一项独立任务收口 `zx/{lower,types,iteration}.zig` 的状态值转换和缓存提交。
4. **Compiler 后端与模块**。推进 `packages/compiler/src/backends/zig/output.zig` 的发布计划与 `packages/compiler/src/zx/modules/parse_cache.zig` 的查找、移交和错误路径。以实际调用边界核查路径、所有权与 I/O 顺序。
5. **CLI 包存储与构建状态**。在 `packages/cli/src/package/store.zig` 与 `cli/compilation/state.zig` 继续收口归档、缓存和状态推进。平台层只保留实际文件、进程和网络 I/O。

按职责分配文件，配置为 `CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`。先阅读 [RULES.md](../../skills/codex-executor/RULES.md) 和 [ORCHESTRATOR.md](../../skills/codex-executor/ORCHESTRATOR.md)。

### 评估与验收

- 绝对量门禁为 `PROD_ZIG_NET <= -1,000`、`EFF_RX_ZX >= +1,500`、`MAX_SINGLE <= +50`、`SEED_NET <= 0`、`unref=0`，至少物理退役两个生产 Zig 文件。主攻核心大文件且 `PROD_ZIG_NET <= -1,800`、`EFF_RX_ZX >= +1,500` 时可豁免文件数。`RATIO` 仅作观测。
- 主控逐条跟进正式调用链，核查 RX/ZX 接管的职责、手写 Zig 实际退出的算法和状态、宿主接口的必要性以及新增 RX/ZX 的引用。任何 Zig 文件搬移、回退手写 Zig、填充行数或新增越界均须返工。
- Wave 139–141 使用 Tier 1。串行收口执行静态检查、`audit_wave.py --wave-gate --check-serve`、Stage 1 和 30 秒主清单冒烟。按改动范围验证 Compiler、Pkgs 和 CLI，空 Stage 0 在 seed 路径受影响时验证。
- **Wave 142 是下一个 Tier 2 里程碑**。如提前涉及性能、分配器、运行时或 Store ABI，在该波触发提前全验。
