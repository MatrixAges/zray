# 自举执行交接文档（HANDOFF）

> 单文件覆写，不堆叠流水账。每次 `/goal` 会话收口时覆写为最新基线与下一波执行计划。

## 1. 当前最新基线（Wave 150 收口）

- **最新主干基线**：本波基于 `master@f652ea043`（含禁用 GitHub push CI、关闭 `CODEX_DELEGATION=off` 切回原生 Swarm、还原完整 `AGENTS.md` 与配套 skill 文档），提交并推送后工作区干净、零后台残余进程。
- **固定 Tier 2 引导器（`stage0`）**：`.zig-cache/verification-tmp/wave150-stage2/bin/zxc-bootstrap`（SHA-256: `b5c8dd9c3671cd98d90047705ea05ded5a0626be3291319ea4a4faf91ae9e256`，clean `stage2 == stage3` 精确匹配且 5 清单 `11,929/11,929` 生成文件 100% 一致，已登记于 `.zig-cache/.cleanup-keep`；旧对照基线 `wave146-stage2` 亦保留于 `.cleanup-keep`）。
- **历史可比基准（静机 3 轮交错冷 `main.json`，`--partitions 4`，`ReleaseSmall`）**：
    - `wave146-stage2`：中位 `wall=8.38s` / `cpu=21.81s`（`infer 3.43s, emit 3.61s, write 0.29s`）
    - `wave150-stage2`：中位 `wall=14.11s`（`+5.73s`）/ `cpu=28.12s`（`+6.31s`；`infer 3.63s, emit 9.58–10.01s, write 0.32s, sys 5.32s`）
    - **性能告警**：`emit` 阶段在 `wave150-stage2` 下出现 `+5.98s` 墙钟 / `+2.34s` `sys` 退化（`w150-stage1` 仅 `emit 3.6s`），主因指向 `W2a` `zxReserveExclusive` `1.5x` 增长在 Arena 交错 SoA 列下触发更多 `remap` 失败后的 `alloc + @memcpy + free`（或 `ZxSlice` 增长热路径）；**Wave 151 须优先定位并收敛该 `emit` 退化**。
- **任务清单状态**：
    - [docs/todos_diagnosis.md](docs/todos_diagnosis.md)：`Stage 0` `[x]`；`Stage 1` 仅余延后的 `S1-A3` `ExternalFunctionTable` 与 `S1-B1` `StringInterner`；**`Stage 2` `W2a` (`S2-A1`) 已全部 `[x]` 并刷新固定引导器**，正式解锁 `W2b`（`S2-B1` + `S2-B2`）与 `W3a`。
    - [docs/todos_self_hosted.md](docs/todos_self_hosted.md)：本波 `PROD_ZIG_NET=-1,023`、`DEL_FILES=5`、`MAX_SINGLE=+39`、`SEED_NET=+0`、`ptrCast=-22`、`op_switch=-2`、`entries=+0`、`cg_store=+0`。

## 2. 本波（Wave 150）已完成交付（详录见 [wave-150.md](waves/wave-150.md)）

- **Track 1（`W2a` / `S2-A1`：`packages/genz` + `packages/core` + `packages/test`）**：
    - 全面落地 24B 无头 `ZxSlice(T)`（`ptr: [*]T = @as([]T, &.{}).ptr, len: usize = 0, cap: usize = 0`）与 `zxReserveExclusive`（`1.5x` + `allocator.remap`），废除堆上负偏移 `ZxHeader`、`.storage` 与 `zxRetract`。
    - `core/src/{columns,facade_view}.zig` 与 `genz/src/zx/{auxiliary,members,value_call/locals}.zig` 落地 `stage0`/`stage1` 双布局 `comptime` 桥（现 `wave150-stage2` 已成为新 `stage0`，下一波可清理双布局旧 `items`/`storage` 分支）。
    - 修复预存缺陷 `genz/src/analysis/uniqueness/sites/before.zx` 普通观察边父表达式完成点检查，根治 `test-loan-lifetime-prototype` `read_overlap.zx` 原地反转竞态；同步更新 `packages/test` pre-W2a `.exclusive` 断言。
- **Track 2（`packages/compiler/src/rx/analysis/`）**：
    - 吸收表达式校验、控制流遍历（`flow.zig` 改为双槽 `lengths: [2]Lengths` 消除 `pending.saved` 别名覆写）、混合项目 RX 调度与 Store 引用至既有 facade，物理删除 4 个 `.zig`：`expression/check.zig`、`flow_compile/traversal.zig`、`project/mixed/rx.zig`、`store/references.zig`。
- **Track 3（`packages/compiler/src/zx/{modules,ir}/`）**：
    - 吸收 `semantic_cache/compiled_context.zig` 及绑定/签名/编译上下文加载至既有前端 facade，物理删除 `compiled_context.zig`。

## 3. 本波（Wave 150）验收实测

- **门禁**：`git diff --check` PASS、`check_repo_rules.py` `REPO_RULES=PASS`、`audit_wave.py --base HEAD --wave-gate --check-serve` `AUDIT=PASS POW=PASS`（`PROD_ZIG_NET=-1,023`、`DEL_FILES=5`、`MAX_SINGLE=+39`、`SEED_NET=+0`、`ptrCast=-22`、`op_switch=-2`、`entries=+0`、`serve_procs=0`）。
- **Tier 2 自编译**：`wave150-stage2 == wave150-stage3` 精确 SHA-256 匹配（`b5c8dd9c...`），5 清单 `11,929/11,929` 文件 100% 逐字节一致。
- **全量回归**：`core` (`1/1`)、`dsl` (`3/3`)、`pkgs` (`8/8`)、`cli` (`69/69` + `35/35`)、`packages/test` Batches A–D 全部 100% 通过（含 `test-arena`、`test-loan-lifetime-prototype` `8/8+6/6`、`11,796/11,796` 唯一性/集合套件、`1,047/1,047`、`269/269`、`161/161`、`test-verification` `66/66`、Store/Watch TS `25/25`）。

## 4. 下一波（Wave 151）建议执行计划

- **优先级 1（性能止血 + `W2a` 双布局清理，或与 `W2b` 协同）**：
    - 先用 1 个轻量探针定位 `wave150-stage2` `emit` `+5.98s` / `sys +2.34s` 根因（重点核查 `zxReserveExclusive` `1.5x` vs `2x` 增长因子、Arena `free`/`remap` 在交错 SoA 列下的行为、`ZxSlice` 按值传递拷贝大小或 `cap` 丢失导致重复重分配），并趁 `wave150-stage2` 已钉选为 `stage0` 清理 `core/src/{columns,facade_view}.zig` 与 `genz/src/zx/` 中旧 `items`/`storage` 双布局桥。
- **优先级 2（按 `todos_diagnosis.md` 串行推进 `W2b`，或单开 Tier 1 调优+自举波后在 Wave 152 做 `W2b` Tier 2）**：
    - **方案 A（推荐：先跑 1 波 Tier 1 性能止血 + 正交自举，把 `emit` 拉回 `<= 4s` 再进 `W2b`）**：
        - Track 1：定位并修复 `wave150-stage2` `emit` `+5.98s` 退化，清理旧 `items`/`storage` 双布局兼容分支；
        - Track 2 & 3：正交推进 `packages/lint/src/` 清零（`SH1-B`）与 `packages/compiler/src/rx/analysis/store/` / `zx/modules/semantic_cache/` 剩余 `.zig` 物理删除，满足 `--wave-gate`（`PROD_ZIG_NET <= -1,000`, `DEL_FILES >= 2`）。
    - **方案 B（直接启动 `W2b` Tier 2：`S2-B1` 非递归 `T[]` 连续平铺/Place Projection/字段重排 + `S2-B2` `CanonicalStruct` 与按值分区桥）**：若方案 A 验证 `emit` 退化只需 1 处小改，也可直接合并进 `W2b` Tier 2 波一并收口。
- **执行纪律**：
    - `CODEX_DELEGATION=off`：使用 Antigravity 原生 `swarm`（3 个 `gemini-4-neon-medium` worker，先读 `skills/swarm-orchestrator/SKILL.md`），严禁调用 `skills/codex-executor/scripts/run_codex.sh`。
    - 所有构建/测试/冒烟一律 `export ZXC_RESIDENT_GENERATOR=0` 且经 `python3 scripts/run_bounded.py --timeout <N> -- <cmd>`；macOS Zig `0.17.1` 下链接 `compiler` 的 `packages/test` 目标使用 `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`；严格遵守 90 分钟 / 3 次压缩硬上限。
