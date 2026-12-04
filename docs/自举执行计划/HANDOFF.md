# 自举执行交接文档（HANDOFF）

> 单文件覆写，不堆叠流水账。每次 `/goal` 会话收口时覆写为最新基线与下一波执行计划。

## 1. 当前最新基线（Wave 152 Tier 2 里程碑收口）

- **最新主干基线**：本波收口提交后工作区干净、零后台残余与 `--serve` 进程。
- **固定 Tier 2 引导器（`stage0`）**：已刷新为 `.zig-cache/verification-tmp/wave152-stage2/bin/zxc-bootstrap`（SHA-256: `0b2afab23d0da524d44af388e380414ca55c85b0259a33d37d860fa3672ef3da`，clean `stage2 == stage3` 精确不动点，5 清单 100% 逐字节一致，已登记于 `.zig-cache/.cleanup-keep`；旧对照固定基线 `wave146-stage2` 亦保留于 `.cleanup-keep`）。
- **最新可比基准（静机 3 轮交错冷 `main.json`，`--partitions 4`，`ReleaseSmall`）**：
    - 固定基线 `wave146-stage2`：中位 `real=7.92s` / `user=18.92s` / `sys=2.91s`（`infer 3,481ms, emit 3,629ms, write 280ms`）
    - 本波 `wave152-stage2`：中位 `real=8.81s`（`+0.89s`）/ `user=23.45s` / `sys=3.31s`（`infer 3,736ms, emit 4,193ms, write 340ms`）
    - 相对 `wave150-stage2`（`emit 11.84s / real 16.36s`）：`emit` 提速 **2.82x（`-7.65s`）**、墙钟下降 **`-7.55s`**，Wave 150/151 性能退化已彻底根治。
- **任务清单状态**：
    - [docs/todos_diagnosis.md](docs/todos_diagnosis.md)：`Stage 0` `[x]`、`W2a` (`S2-A1`) `[x]` 且 `emit`/`infer` 性能退化已根治并通过 Tier 2 全量验证刷新引导器；**Wave 153 起可推进 `W2b`（`S2-B1` 非递归 `T[]` 平铺 + 字段重排 + `CanonicalStruct` 合一）或继续正交推进 Stage 1 剩余 / 自举轨道**。
    - [docs/todos_self_hosted.md](docs/todos_self_hosted.md)：本波 `PROD_ZIG_NET=-1,155`、`DEL_FILES=5`、`MAX_SINGLE=+26`、`SEED_NET=+0`、`EFF_RX_ZX=+1,023`、`new_files=11`、`unref=0`、`ptrCast=-2`、`op_switch=-1`、`entries=+0`、`cg_store=+0`。

## 2. 本波（Wave 152）已完成交付（详录见 [wave-152.md](waves/wave-152.md)）

- **Track 1（`genz` `emit` 性能根治 + 零分配契约保全：`packages/genz/src/analysis/`）**：
    - 解耦 `element_storage[List(Obj)]` 与 `selected[Obj]`，新增 `state/{grown,grown_table,has_list,native_tuples,pure_built}.zx` 与 `types/shared/inline_list.zx`；消除 `.d.zx` 深层子对象装箱与 `access/projection/raw.zx` 只读 `fromSlice(...).view()`，并在 `frozen.zx` 保留 `pure_built` 与全可选分发信封（`all_optional`）内联布局，实现 `emit 11.84s -> 4.19s`（2.82x）且 `test-type-validation` 105/105 零分配全绿。
- **Track 2（`packages/compiler/src/rx/` 监视表与流程自举，`DEL_FILES=3`）**：
    - 物理删除 `watchlist.zig`、`watchlist/wake.zig`、`project/constraints/watchlist_run.zig`（及旧 `watchlist/plan.zx`），以 $O(1)$ 事件驱动纯 ZX 分桶监视表（`watchlist/{model,seed,next}.zx` + `solve/{model,start,step_watchlist}`）端到端替换；吸收 `enum_member.zx` 并精简 `prepare.zig`/`flow_compile.zig`/`flow.zig`/`contracts.zig`/`source_graph.zig`；修复 `rx/analysis/project.zig:47` RLS 空 arena 拷贝泄漏（`test-library-initializers` 与 `test-rx-inference` 零泄漏全绿）。
- **Track 3（`packages/compiler/src/zx/` & `backends/zig/` 自举与索引持久化修复，`DEL_FILES=2`）**：
    - 物理删除 `zx/analysis/types/index_refresh.zig` 与 `zx/modules/project/target/registry.zig`，吸收类型索引刷新、包选择（`ready.zx`/`admit.zx`）、`unit_meta` 融合与 `manifest_digest.zx`；精简 `output.zig`/`modules.zig`/`library.zig`/`cache.zig` 等；修复 `link/source/workflow/host.zig` 等处 `TypeHashIndex` `index_update` 持久化漏接（`infer 9.51s -> 3.74s`）。
- **工程纪律更新**：按用户要求将单波硬上限放宽至 **180 分钟 / 6 次上下文压缩**，同步更新 `AGENTS.md`、`docs/user_request.jsonl`、任务清单与交接/委托脚本。

## 3. 本波（Wave 152）Tier 2 里程碑验收实测

- **门禁**：`git diff --check` PASS、`check_repo_rules.py` `REPO_RULES=PASS`、`audit_wave.py --base HEAD --wave-gate --check-serve` `AUDIT=PASS POW=PASS`（`PROD_ZIG_NET=-1,155`、`DEL_FILES=5`、`MAX_SINGLE=+26`、`SEED_NET=+0`、`EFF_RX_ZX=+1,023`、`ptrCast=-2`、`op_switch=-1`、`entries=+0`、`serve_procs=0`）。
- **3 阶段自编译与对照**：`wave152-stage2 == wave152-stage3` 二进制 SHA-256 `0b2afab23d0da524d44af388e380414ca55c85b0259a33d37d860fa3672ef3da` 逐字节一致；5 清单（`collections`/`execution`/`growth`/`host`/`main`）生成 Zig 100% `EXACT_MATCH`。
- **全量回归（`-Dstage0=.../wave152-stage2/bin/zxc-bootstrap -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：`core`/`dsl`/`pkgs`/`compiler`/`cli` 与 `packages/test` Batches A–D 全部 100% PASS。

## 4. 下一波（Wave 153）建议执行计划

- **验收等级**：**Tier 1 常规快迭代波**（下次 Tier 2 里程碑为 **Wave 157**；若本波推进触及结构体/桥 ABI 的 `W2b`，则按 `todos_diagnosis.md` 在 `W2b` 落地波触发 Tier 2 刷引导器）。
- **推荐正交 3 轨选型（二选一，均须满足 `--wave-gate`：`PROD_ZIG_NET <= -1,000`、`DEL_FILES >= 2`、`MAX_SINGLE <= +50`）**：
    - **方案 A（推荐 · 推进 `todos_diagnosis.md` `W2b` 预备/落地 + 2 条正交自举轨）**：
        - **Track 1（`W2b` `S2-B1`/`S2-B2` 实盘先审后改：`packages/genz/src/{analysis/{state,types,expressions/read},zx/types.zig}`）**：非递归 `T[]` 平铺、字段重排与 `CanonicalStruct` 合一（若改动结构体 ABI，则本波收口走 Tier 2 刷 `wave153-stage2`）。
        - **Track 2（`SH4-W2/W3`：`packages/compiler/src/rx/analysis/{inference,project/constraints,call,store,gateway}`）**：继续整文件剥离剩余 `inference/{objects,sequences,expression,scope,nodes}.zig` 或 `call/target.zig` 等纯调度 `.zig`。
        - **Track 3（`SH1-B` + `SH3`/`SH4-W4`：`packages/lint` 业务 `.zig` 清零 或 `packages/compiler/src/{zx/modules,backends/zig}`）**：整文件 `git rm` `lint/src/source.zig`（89L）或 `zx/modules/{cache_retention,parse_cache,ownership/check}.zig` / `backends/zig/` 可剥离纯逻辑模块。
    - **方案 B（纯 Tier 1 高速自举收口波，不碰 ABI）**：
        - 3 条纯自举正交轨并行清扫 `packages/lint`（`SH1-B` 清零）、`packages/compiler/src/rx/analysis/`（`SH4-W2`）与 `packages/compiler/src/zx/modules/`（`SH3-W2`），3–5 分钟 Tier 1 快速验收推进。
- **执行纪律**：
    - `CODEX_DELEGATION=off`：使用 Antigravity 原生 `swarm`（3 个 `gemini-4-neon-medium` worker，先读 `skills/swarm-orchestrator/SKILL.md`），严禁调用 `skills/codex-executor/scripts/run_codex.sh`；派单前主控须先完成只读调研与方案定案。
    - 所有构建/测试/冒烟一律 `export ZXC_RESIDENT_GENERATOR=0` 且经 `python3 scripts/run_bounded.py --timeout <N> -- <cmd>`；macOS Zig `0.17.1` 下链接 `compiler` 的 `packages/test` 目标使用 `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`；严格遵守 **180 分钟 / 6 次压缩** 硬上限。
