# Wave 142 自举交接单（Tier 2 里程碑波）

## 当前基线

- **Wave 141**。已完成共享构建集成、Tier 1 增量验收与空 Stage 0 构建验证，最新代码位于本交接单所在提交之前紧邻的 Wave 141 提交（此前基线为 `a0d044e4d`）。详情见 [Wave 141 验收记录](waves/wave-141.md)。
- **固定 Stage 0**。当前仍沿用 `.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap`（SHA-256 `011601163d11fec70e4319cbe2761e1e92228dde2fbafad3f31e40f79d7c32ec`，登记于 `.zig-cache/.cleanup-keep`）。Wave 142 作为 **Tier 2 里程碑波**，将在通过三阶段一致与全套回归后刷新并钉选新的 `stage2` 引导器，随后更新 `.zig-cache/.cleanup-keep` 并清理旧引导器。
- **治理与库存实测（Wave 141 收口）**：
    - 门禁指标：`AUDIT=PASS POW=PASS`，`PROD_ZIG +2026/-3553 NET=-1527`（`RATIO=0.5702`），`MAX_SINGLE=+50`（`packages/compiler/src/zx/modules/artifact.zig`），`SEED_NET=+0`，物理删除 4 个生产 `.zig` 文件（`zx/ir/compare/initializer.zig`、`zx/modules/artifact/prepared/run.zig`、`zx/modules/compiled/initializer_registry.zig`、`zx/modules/project/execution/signatures/module.zig`），`EFF_RX_ZX=+1846`（`unref=0`、`micro_wrap=0`），`ptrCast=-53(+30/-83)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`serve_procs=0`、受保护目录零改动。
    - 逃生口子库存：`mutable_opaque=2`（`Genz`）、`opaque=1`（`Core AtomicRows`）、原子读 `8`（`Genz`）、业务 `.d.zx` `58` 文件 / `54` 声明（`CLI 20/12`、`Compiler 6/0`、`Genz 22/6`、`Core 10/36`、`Pkgs 0/0`；含 `Std` 共 `81/244`）、`.store.rx` `131`（非 `CLI` `102`）、`void` ZX `166`（授权 `165` / 纯校验 `1` / 越界 `0`）、`std` `opaque/mutable_opaque=0`、`zig:*` 与内存写 `0`。
    - 剩余非 seed `.zig` 分布（`src` 排除 `tests/` 与 `uniqueness/atomic/`）：`compiler` `132f / 47,209L`、`genz` `85f / 17,207L`、`cli` `36f / 7,079L`、`lint` `2f / 999L`、`pkgs` `2f / 243L`。

## Wave 142 执行计划（每 5 波里程碑全验波）

| IDEA          | 本波计划                                                                                                                                                                                                                                                                                                                                 |
| ------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 聚焦 **Compiler 后端/验证/库/前端活跃转换、`Compiler RX` 核心推理、Genz 降级/唯一性及 2 个 `mutable_opaque` 句柄收口、CLI 命令驱动与宿主边界压缩**，继续大步整文件淘汰 `.zig`；收口后执行 **Tier 2 全量里程碑验收**并刷新固定 `stage2` 引导器。                                                                                          |
| Data · 证据   | Wave 141 验收记录、当前 `HEAD`、固定 `wave138/stage2`、`packages/{compiler,genz,cli}` 剩余非 seed `.zig` 分布与 [越界写法治理清单](越界写法治理清单.md)。                                                                                                                                                                                |
| Edges · 边界  | 保护 `packages/genz/src/analysis/uniqueness/atomic/`；遵守 `PROD_ZIG_NET <= -1,000`、`EFF_RX_ZX >= +1,500`、`DELETED_PROD_ZIG >= 2`（或单文件大块破壁 `<= -1,800`）、`MAX_SINGLE <= +50`、`SEED_NET <= 0`、`unref=0`、零新增越界；严格执行 1-entry manifest 隔离排查，严禁退回 Zig 或 Zig→Zig 拼文件。                                   |
| Answer · 验收 | 通过 `audit_wave.py --base HEAD --wave-gate --check-serve`、清缓存 3 阶段自编译（`stage1 == stage2 == stage3`）、8 清单 + `standard_abi` 逐字节对照、3 轮交错冷 `main` 基准与全部 10 项串行回归套件；更新独立 `wave-142.md` 与总览台账，刷新固定 `stage2` 与 `HANDOFF.md`，全量提交推送后自动接力至 Wave 143（下一批 Tier 1 快迭代波）。 |

### 优先攻坚目标（避开 pure seed，专攻活跃大块与边界销项）

1. **Compiler 后端、库、输入与验证（`packages/compiler/src/{backends,library,inputs,verification}`）**：重点削减 `backends/zig/modules.zig`（1,169L）、`cache.zig`（1,057L）、`library.zig`（986L）、`verification/root.zig`、`library/root.zig`、`inputs/generation.zig`、`backends/hardware/root.zig` 中的编码解码、缓存持久状态、库导出和符号求值逻辑，淘汰已解除引用的旧生成器入口与内部 `.zig`。
2. **Compiler RX 与 ZX 前端/分析（`packages/compiler/src/{rx,zx}`）**：跳过 `zx/analysis/analyzer.zig`（3,186L）和 `zx/frontend/parser.zig`（1,368L）中仅服务 `stage0=""` 的纯 seed 逻辑，主攻 `rx/analysis/project/prepare.zig`（1,342L）、`inference/types.zig`（1,190L）、`project/constraints.zig`（1,154L）、`project/flow.zig`、`flow_compile.zig`、`program.zig` 及 `zx/frontend/{module_result,parse,resources/root,format_xml}.zig`、`zx/modules/{project,parse_cache,project/target/host,link/source}.zig` 的活跃生成分支。
3. **Genz 唯一性与降级（`packages/genz/src`）**：推进 `zx/uniqueness/function.zig`（979L）、`zx/types.zig`（526L）、`zx/uniqueness/memo.zig`（497L）、`zx/uniqueness/program/{visits,driver}.zig`（461L / 442L）、`zx/module/execution/frame.zig`（457L）、`zx/lower.zig` 与 `zx/construction/publication.zig` 迁入 RX/ZX/`<Store>`；尝试收口 `frames.d.zx`（`Lowering`）与 `ast/rows/`（`AstSink`）剩余 `2` 个 `mutable_opaque` 句柄及生成阶段元组/Store 边界，力争使 `mutable_opaque` 清零或净降。
4. **CLI 命令驱动与 `.d.zx` 边界压缩（`packages/cli/src`）**：主攻 `cli/compilation/{state,emit}.zig`（500L+）、`cli/rx/{load,collection,compile}.zig`、`cli/sources.zig`、`cli/watch/observation/read.zig`、`cli/library/analyze.zig`、`cli/build/native.zig` 与 `package/store.zig`，继续整文件淘汰内部 `.zig` 并将业务 `.d.zx` 声明（CLI 12 条 / Genz 6 条 / Core 36 条）向最小 OS/进程/I/O 原语收敛。

### 调度与 Tier 2 里程碑验收要求

- **并发执行**：继续按 `CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6` 遵循 [ORCHESTRATOR.md](../../skills/codex-executor/ORCHESTRATOR.md) 与 [RULES.md](../../skills/codex-executor/RULES.md) 拆分为互斥切片（如 `cli`、`rx`、`comp-back`、`zx-mod`、`zx-front`、`genz-lower`、`genz-uniq` 等，严禁与受保护目录重叠），并行阶段只做编辑、窄静态检查与 1-entry `$STAGE0` 探针，随后由单个串行 `closeout` worker 收口 `entries.zig`、`parser.zig` 与 Tier 2 全验。
- **Tier 2 全量里程碑验收清单（Wave 142 必过）**：
    1. 清理目标缓存后执行三阶段自编译（`stage1 -> stage2 -> stage3`），核验 `stage1 == stage2 == stage3` 产物一致；
    2. 执行 8 清单 + `standard_abi` 生成输出逐字节对照；
    3. 执行 3 轮交错冷 `main` 基准（对比固定基线并记录单波/累计时间与内存；若累计退化 >3s 必须定位）；
    4. 串行跑完全部 10 项回归测试套件（含 Compiler、Pkgs、CLI、`stage0=""`、Store 运行时/代码生成/诊断等全套）；
    5. 通过 `audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS POW=PASS`、`serve_procs=0`）、更新 `wave-142.md` / `README.md` / `越界写法治理清单.md`，并把新验收的 `stage2` 引导器登记到 `.zig-cache/.cleanup-keep`、清理过期临时产物与旧 `wave138/stage2`。
