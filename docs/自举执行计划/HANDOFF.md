# 自举执行交接文档（HANDOFF）

> 单文件覆写，不堆叠流水账。每次 `/goal` 会话收口时覆写为最新基线与下一波执行计划。

## 1. 当前最新基线（Wave 151 收口）

- **最新主干基线**：本波收口提交后工作区干净、零后台残余与 `--serve` 进程。
- **固定 Tier 2 引导器（`stage0`）**：仍为 `.zig-cache/verification-tmp/wave150-stage2/bin/zxc-bootstrap`（SHA-256: `b5c8dd9c3671cd98d90047705ea05ded5a0626be3291319ea4a4faf91ae9e256`，clean `stage2 == stage3` 精确匹配，已登记于 `.zig-cache/.cleanup-keep`；旧对照基线 `wave146-stage2` 等亦保留于 `.cleanup-keep`）。
- **历史可比基准（静机 3 轮交错冷 `main.json`，`--partitions 4`，`ReleaseSmall`）**：
    - `wave146-stage2`：中位 `wall=8.38s` / `cpu=21.81s`（`infer 3.43s, emit 3.61s, write 0.29s`）
    - `wave150-stage2`：中位 `wall=14.11s`（`+5.73s`）/ `cpu=28.12s`（`+6.31s`；`infer 3.63s, emit 9.58–10.01s, write 0.32s, sys 5.32s`）
    - **Wave 151 已定位根因（待 Wave 152 修复）**：实测剖析 `library.create` 确认瓶颈集中在 `TypeDefinitions.build`（`executeValue=4,129ms`、`typeDecls=5,739ms`）与 `Uniqueness`（`3,330ms`），对比 `wave146` 与 `wave150` 生成输出定位明确：`bench_s2_out`（164.4MB）出现 `168,961` 处 `fromSlice(` 与 `7,421` 处 `zxReserveExclusive`（vs `bench_146_out` `0` 处 `fromSlice(`），根因在于 `genz/src/analysis/state/select.rx` 对含列表字段的记录（`Fields`、`Bindings`、`Origins`、`Passed`、`Shared`、`Table` — 全仓 444 处构造点、71 处位于 `while` 循环体）装箱存为 16B `[]const T` 而丢失 `.cap`；`wave150` 移除堆上负偏移 `ZxHeader` 后，每次循环追加均经 `fromSlice(..., 0)` 从 `cap = 0` 重建并调用 `.view()` 丢弃容量，造成每步 $O(N^2)$ `alloc + @memcpy`。
- **任务清单状态**：
    - [docs/todos_diagnosis.md](docs/todos_diagnosis.md)：`Stage 0` `[x]`、`W2a` (`S2-A1`) `[x]`（Wave 151 已完成 `.items`/`.storage` 双布局兼容桥清理并完整定位 `emit` 退化根因）；**Wave 152 须优先修复上述 `emit` 444 处 `fromSlice(..., 0)` 退化并跑 Tier 2 刷新固定引导器，随后推进 `W2b`（`S2-B1` + `S2-B2`）**。
    - [docs/todos_self_hosted.md](docs/todos_self_hosted.md)：本波 `PROD_ZIG_NET=-1,028`、`DEL_FILES=2`、`MAX_SINGLE=+37`、`SEED_NET=+0`、`EFF_RX_ZX=+428`、`new_files=11`、`unref=0`、`ptrCast=-3`、`op_switch=-1`、`entries=+0`、`cg_store=+0`。

## 2. 本波（Wave 151）已完成交付（详录见 [wave-151.md](waves/wave-151.md)）

- **Track 1（`emit` 根因定位 + 双布局清理 + 死代码清扫：`packages/core`, `packages/genz`, `packages/compiler/src/{zx,backends/zig,root.zig}`）**：
    - 完成 `wave150` `emit` 退化完整归因（锁定 `state/select.rx` 含列表记录装箱导致 71 处循环 `fromSlice(..., 0)` + `zxReserveExclusive` $O(N^2)$ 拷贝），受 90 分钟 / 3 次压缩上限触发留作 Wave 152 首项修复；清理 `core/src/{columns,facade_view}.zig` 与 `genz/src/zx/auxiliary.zig` 旧 `items`/`storage` 双布局兼容桥，并删除 `core`/`genz`/`zx`/`backends/zig` 0 调用死函数与重导出（`-297L`）。
- **Track 2（`packages/compiler/src/rx/analysis/inference/` + `project/constraints` 自举，`DEL_FILES=2`）**：
    - 消除 `unify` 多轮对齐/字段乒乓并吸收 `fields/{read_view.rx,site_from_view.zx}`、`unify/{start.rx,align_fields.rx,alignment_names.zx,publish_effect.zx}` 与 `watchlist/{model,plan}.zx`，物理删除 `occurs_state.zig`（`-27L`）、`watchlist_target.zig`（`-42L`）及 `alignment_request.zx`，并精简 `types.zig`（`-170L`）等（`NET=-319L`、`EFF_RX_ZX=+261`）。
- **Track 3（`packages/compiler/src/rx/` 顶层与流程自举）**：
    - 吸收 `schema/attribute/find.zx`、`source_graph/cycle_edge.zx`、`result_name/resolve_node.zx`、`store/initializer` 与 `gateway/limits.zx`（`EFF_RX_ZX=+167`），清理 `rx/modules.zig`（`-175L`）、`rx/root.zig`（`-40L`）等 0 调用逻辑（`NET=-425L`）。

## 3. 本波（Wave 151）Tier 1 验收实测

- **门禁**：`git diff --check` PASS、`check_repo_rules.py` `REPO_RULES=PASS`、`audit_wave.py --base HEAD --wave-gate --check-serve` `AUDIT=PASS POW=PASS`（`PROD_ZIG_NET=-1,028`、`DEL_FILES=2`、`MAX_SINGLE=+37`、`SEED_NET=+0`、`EFF_RX_ZX=+428`、`ptrCast=-3`、`op_switch=-1`、`entries=+0`、`serve_procs=0`）。
- **格式与静态检查**：变更/新建 `.rx`/`.zx` 全数通过 `zxc fmt --check` & `lint`（`FMT_LINT=PASS`）；全部修改 `.zig` 通过 `zig ast-check`。
- **增量自编译与回归（`ZXC_RESIDENT_GENERATOR=0`，`-Dstage0=.../wave150-stage2/bin/zxc-bootstrap -Dgenerated-partitions=4`）**：
    - `w151-stage1` 构建（`ReleaseSmall`）：`STAGE1_BUILD=PASS` → `smoke_stage1.py --timeout 30`：`STAGE1_SMOKE=PASS`（`16.1s`，`infer 3561ms, emit 10094ms, write 206ms`）。
    - `packages/core`（`ReleaseSmall`）：PASS；`packages/pkgs`（`ReleaseSmall`）：PASS；`packages/compiler` `test-rx`（`ReleaseSmall`）与 `test`（`ReleaseSafe`）：`COMPILER_TESTS=PASS`。

## 4. 下一波（Wave 152）建议执行计划

- **优先级 1（性能根治 + Tier 2 里程碑刷新引导器）**：
    - **Track 1（`genz/src/analysis/state/`、`genz/src/analysis/`）**：直接解决 Wave 151 定位的 **444 处 `fromSlice(..., 0)` / 71 处循环体 `zxReserveExclusive` $O(N^2)$ 拷贝问题**：在 `genz/src/analysis/state/select.rx`（及配套 `state/`/`iteration/` 转换规则）中为含列表成员记录保留 `ZxSlice(T)` `.cap`（取消退化为 16B `[]const T` 的无头装箱，确保兼容元组/`State<->Abi`/借用语义；或将循环状态的列表字段标量化提升），目标将 `emit` 从 `10s` 打回 **`<= 4s`**。
- **优先级 2（正交自举凑足 `--wave-gate`）**：
    - **Track 2（`SH4-W1/W2` 深化：`rx/analysis/{store,gateway,inference/watchlist}`）**：继续吸收 `rx/analysis/inference/watchlist/{wake.zig,watchlist.zig}`（`wake.zig` 50L + `watchlist.zig` 61L）、`scope.zig`/`objects.zig` 与 `rx/analysis/call/target.zig` 等可删 `.zig`。
    - **Track 3（`SH1-B` + `SH3-C/B`：`packages/lint` 业务 `.zig` 清零 或 `compiler/src/zx/ir` / `modules/cache_retention.zig` / `ownership/check.zig` 整文件 `git rm`）**：整批迁入纯 RX/ZX 满足 `PROD_ZIG_NET <= -1,000` 与 `DEL_FILES >= 2`。
- **Wave 152 验收等级（Tier 2 里程碑，每 5 波到期节点 `Wave 147 -> Wave 152`，且含代码生成热路径变更）**：
    - 收口须跑通清缓存 3 阶段自编译（`stage1 == stage2 == stage3`）、清单逐字节对照、静机 3 轮交错冷 `main.json` 基准（对比固定基线 `wave146-stage2` 确认 `emit <= 4s` / `wall <= 9s`）、全量 `packages/test` 回归并刷新钉选 `wave152-stage2` 引导器。
- **执行纪律**：
    - `CODEX_DELEGATION=off`：使用 Antigravity 原生 `swarm`（3 个 `gemini-4-neon-medium` worker，先读 `skills/swarm-orchestrator/SKILL.md`），严禁调用 `skills/codex-executor/scripts/run_codex.sh`。
    - 所有构建/测试/冒烟一律 `export ZXC_RESIDENT_GENERATOR=0` 且经 `python3 scripts/run_bounded.py --timeout <N> -- <cmd>`；macOS Zig `0.17.1` 下链接 `compiler` 的 `packages/test` 目标使用 `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`；严格遵守 90 分钟 / 3 次压缩硬上限。
