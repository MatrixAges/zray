# 自举执行交接文档（HANDOFF）

> 单文件覆写，不堆叠流水账。每次 `/goal` 会话收口时覆写为最新基线与下一波执行计划。

## 1. 当前最新基线（Wave 153 Tier 1 收口）

- **最新主干基线**：本波收口提交后工作区干净、零后台残余与 `--serve` 进程（前序基准提交 `master@86a3f36d9`）。
- **固定 Tier 2 引导器（`stage0`）**：继续沿用 `.zig-cache/verification-tmp/wave152-stage2/bin/zxc-bootstrap`（SHA-256: `0b2afab23d0da524d44af388e380414ca55c85b0259a33d37d860fa3672ef3da`，clean `stage2 == stage3` 精确不动点，已登记于 `.zig-cache/.cleanup-keep`；旧对照固定基线 `wave146-stage2` 亦保留于 `.cleanup-keep`）。
- **最新可比基准（Wave 152 Tier 2 静机 3 轮交错冷 `main.json`，`--partitions 4`，`ReleaseSmall`）**：
    - 固定基线 `wave146-stage2`：中位 `real=7.92s` / `user=18.92s` / `sys=2.91s`（`infer 3,481ms, emit 3,629ms, write 280ms`）
    - `wave152-stage2`：中位 `real=8.81s`（`+0.89s`）/ `user=23.45s` / `sys=3.31s`（`infer 3,736ms, emit 4,193ms, write 340ms`）
    - 本波新编 `wave153-stage1` 单 manifest（unpartitioned `ReleaseSmall`）冒烟：`11.4s`（`infer 3,940ms, emit 4,665ms, write 200ms`，4,960 模块 / 3,693 生成文件）。
- **任务清单状态**：
    - [docs/todos_diagnosis.md](docs/todos_diagnosis.md)：`Stage 0` `[x]`、`W2a` (`S2-A1`) `[x]`、`W2b Phase 1` 完成（`S2-B1.3` 已实盘关闭并由 `.auto` 原生替代、`S2-B2.2` Phase 1 `bridge.zig` 6→16 参数升级 `[x]`）；剩余 `W2b Phase 2`（`element_storage.zx` `.inlined` + `Place Projection` + `CanonicalStruct` 合一 + Tier 2 刷引导器）已按阶段拆清，待 Wave 154 落地。
    - [docs/todos_self_hosted.md](docs/todos_self_hosted.md)：Wave 153 `PROD_ZIG_NET=-1,099`、`DEL_FILES=5`、`MAX_SINGLE=+24`、`SEED_NET=+0`、`EFF_RX_ZX=+1,173`、`new_files=17`、`unref=0`、`ptrCast=-3`、`commit_fn=-1`、`op_switch=+0`、`entries=+0`、`cg_store=+0`。

## 2. 本波（Wave 153）已完成交付（详录见 [wave-153.md](waves/wave-153.md)）

- **Track 1（`W2b Phase 1` `bridge.zig` + `packages/genz/src/`，`DEL_FILES=2`，净减 `-373L`）**：
    - 升级 `packages/compiler/build/partition/bridge.zig` 至 `take0..take16` 与通用 `@call(.always_inline, ...)`（保留 `callconv(.c)` 指针元组 ABI）；物理删除 `zx/aggregate.zig`（`-67L`）与 `zx/expressions/regular.zig`（`-20L`），吸收进 `tasks/parallel/execute/object_*` 并精简 `evaluate.zig`（`-124L`）、`functions/body.zig`（`-89L`）与 `module/execution/frame.zig`（`-93L`）。
- **Track 2（`packages/compiler/src/rx/` 控制器写入与推理收敛，`DEL_FILES=1`，净减 `-305L`）**：
    - 物理删除 `rx/analysis/program/control/writer.zig`（`-168L`，`-1 commit_fn`、`-1 switch (kind)`），将其吸收至 `program/control/write/*.zx` 与 `statements/traversal/`；精简 `statements.zig`（`-17L`），在 `scope/read.rx` 吸收 `bindings/require.rx`（`-18L`），并消除 `MergeAction` 分支精简 `inference/types.zig`（`-131L`）。
- **Track 3（`packages/compiler/src/{zx,backends}/` 类型隔离、绑定与后端自举，`DEL_FILES=2`，净减 `-421L`）**：
    - 物理删除 `zx/modules/artifact/type_builder.zig`（`-113L`，合入 `ArtifactExtract`）与 `zx/modules/binding/input.zig`（`-117L`，吸收至 `binding/delivery/` 并将 `binding.zig` `-64L`、`delivery/frame.zig` `-35L`）；将 `backends/zig/modules.zig` `Frame.commit` 链表复用吸收进 `function_sources/updates/`，并将 `backends/zig/library.zig` `StoreInitializerSelection`/`Validation`（`-83L`）并入 `store_initializers/workflow/`。

## 3. 本波（Wave 153）Tier 1 验收实测

- **门禁**：`git diff --check` PASS、`check_repo_rules.py` `REPO_RULES=PASS`、`audit_wave.py --base HEAD --wave-gate --check-serve` `AUDIT=PASS POW=PASS`（`PROD_ZIG_NET=-1,099`、`DEL_FILES=5`、`MAX_SINGLE=+24`、`SEED_NET=+0`、`EFF_RX_ZX=+1,173`、`ptrCast=-3`、`commit_fn=-1`、`entries=+0`、`serve_procs=0`）。
- **格式与构建**：`79/79` 改动/新建 `.zx`/`.rx` 过 `fmt --check`/`lint`；`stage1` 编译过关且 `smoke_stage1.py` **`STAGE1_SMOKE=PASS`**（`11.4s`）。
- **测试（`-Dgenerated-partitions=4`）**：`compiler test`（`ReleaseSafe`）、`pkgs build`、`cli build` & `cli test`、`packages/test` 7 项定向套件（含 `test-rx-task-output` 32/32）及 CLI `store_paths_test.ts`（16/16）/ `watch_test.ts`（1/1）全部通过。

## 4. 下一波（Wave 154）建议执行计划

- **验收等级与硬门禁提示**：
    - `W2b Phase 2`（`element_storage.zx` `.inlined` + `Place Projection` + `CanonicalStruct` 合一）涉及核心生成布局与 ABI，**必须执行 Tier 2 里程碑全验（clean `stage2 == stage3` 不动点 + 5 清单逐字节一致 + 3 轮冷基准 + Batches A–D 全量回归 + 刷新 `wave154-stage2` 引导器）**。
    - 同时本波也须满足 `--wave-gate`（`PROD_ZIG_NET <= -1,000`、`DEL_FILES >= 2`、`MAX_SINGLE <= +50`，严禁 Zig->Zig 搬运），故建议按 3 条 `--owns` 严格互斥轨道同步推进：
        - **Track 1（`W2b Phase 2` ABI 核心：`packages/genz/src/{analysis/{state/element_storage*,types/state,expressions/read},zx/types.zig}`, `packages/std/src/**`, `packages/core/IR契约.md`, `packages/test/**`）**：将非自递归 `List(T)` 切至 `.inlined` 平铺 + `FieldRead(IndexRead)` `&list.ptr[idx].field` Place Projection + `CanonicalStruct` 合一（废除 `zx_origin` 与内部 `toPublic_*`/`fromPublic_*`）；注意评估先由 `genz` + `std` 开单轨过 `stage1` / 双布局过渡或直接按全仓一致契约切换后过 Tier 2。
        - **Track 2（`SH4` `packages/compiler/src/rx/` 正交自举删减轨，目标 `-400..-550L` & `DEL >= 2`）**：优先整文件吸收并删除 `rx/analysis/store/{registry,initializer}.zig`、`rx/analysis/inference/{bindings,objects,sequences,nodes,scope}.zig` 或 `rx/analysis/call/library_bindings.zig` 中的纯调度逻辑至 `rx_analysis_facade`/`execution_rx_facade`。
        - **Track 3（`SH1-B`/`SH3`/`SH4-W4` 正交自举删减轨：`packages/lint/src/` 或 `packages/compiler/src/{zx,backends/zig}`，目标 `-450..-600L` & `DEL >= 2`）**：吸收并物理删除 `zx/modules/project/execution/{entry,body}.zig` 或 `zx/frontend/resources/root.zig` / `backends/zig/{modules,library,cache,output}.zig` 中的纯逻辑，确保不触碰 `packages/genz/` 与 `packages/compiler/src/rx/`。
- **执行纪律**：
    - 先审核并确认 `W2b Phase 2` 对 `std`/`test`/`core`/`cli` 的全影响面再派发 3 个 `gemini-4-neon-medium` Swarm worker（`CODEX_DELEGATION=off`），严禁将调研或 ABI 设计交给 worker 猜。
    - 严格遵守 `export ZXC_RESIDENT_GENERATOR=0`、`run_bounded.py`、macOS `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`，及 **180 分钟 / 6 次压缩** 硬上限。
