# 自举执行交接文档（HANDOFF）

> 单文件覆写，不堆叠流水账。每次 `/goal` 会话收口时覆写为最新基线与下一波执行计划。

## 1. 当前最新基线（Wave 154 Tier 2 里程碑收口）

- **最新主干基线**：本波收口提交后工作区干净、零后台残余与 `--serve` 进程（前序基准提交 `master@27b582ff8`）。
- **固定 Tier 2 引导器（`stage0`）**：`.zig-cache/verification-tmp/wave154-stage2/bin/zxc-bootstrap`（SHA-256: `2f8447dac5679be73204d3207ec65381388912f9f75e504447f5423873e7d385`，clean `stage2 == stage3` 精确不动点 + 5 清单 `EXACT_MATCH`，已登记于 `.zig-cache/.cleanup-keep`；旧对照固定基线 `wave146-stage2` 亦保留于 `.cleanup-keep`，已退役 `wave152-stage2` 已清理）。
- **最新可比基准（Wave 154 Tier 2 静机 3 轮交错冷 `main.json`，`--partitions 4`，`ReleaseSmall`）**：
    - 固定基线 `wave146-stage2`：中位 `real=7.92s` / `user=18.95s` / `sys=3.03s`（`infer 3,484ms, emit 3,639ms, write 288ms`）
    - `wave154-stage2`：中位 `real=8.78s`（`+0.86s` vs `wave146-stage2`，`-0.03s` vs `wave152-stage2` `8.81s`）/ `user=23.60s` / `sys=3.46s`（`infer 3,819ms, emit 4,104ms, write 305ms`）
    - `wave154-stage1` 冒烟（unpartitioned `ReleaseSmall`）：`10.1s`（`infer 3,769ms, emit 4,122ms, write 199ms`，4,966 模块 / 3,698 生成文件）。
- **任务清单状态**：
    - [docs/todos_diagnosis.md](docs/todos_diagnosis.md)：`Stage 0` `[x]`、`W2a` (`S2-A1`) `[x]`、`W2b Phase 1` `[x]`、`W2b Phase 2A`（`element_storage.zx` `.inlined` + `origin_storage.zx` 裁剪内部 `zx_origin` + `Tuple`/`TupleField` & 内联列表 Place Projection + Tier 2 刷新 `wave154-stage2`）`[x]`；剩余 **`W2b Phase 2B`**（公开 `visible` `zxc_abi` `CanonicalStruct` 与 `packages/std/src/**`、`test` 值优先切换 + 移除 `toPublic_*`/`fromPublic_*`）。
    - [docs/todos_self_hosted.md](docs/todos_self_hosted.md)：Wave 154 `PROD_ZIG_NET=-1,054`（`+813 / -1,867`）、`DEL_FILES=6`、`MAX_SINGLE=+39`、`SEED_NET=+0`、`EFF_RX_ZX=+1,443`、`new_files=20`、`unref=0`、`ptrCast=-9`、`commit_fn=+0`、`op_switch=-1`、`entries=+0`、`cg_store=+0`。

## 2. 本波（Wave 154）已完成交付（详录见 [wave-154.md](waves/wave-154.md)）

- **Track 1（`W2b Phase 2A` ABI 核心 + `packages/genz/src/`，`DEL_FILES=5`）**：
    - 完成 `element_storage.zx` 非 `visible` 非自递归 `List(T)` `.inlined` 平铺、新增 `origin_storage.zx` 裁剪非逃逸内部聚合体 `__zx_origin_*`（同步打通 `construction`、`collections/pop/request.zx`、`object_update`、`scope/bindings`、`state/conversion/emit/bind_operand.zx` 与 `value/call/argument.zx` `inline_object`）、以及 `access/projection` & `expressions/read` 的 `Tuple`/`TupleField` & `.inlined` 列表元素 Place Projection。
    - 修复 `genz/src/zx/expressions/evaluate.zig` `refreshViews` + `scope.zig` 在 `MembersTrim` 扩桶后的切片失效问题；物理删除 `zx/{expressions/exchange,functions/adapter,iteration_consumer,state,uniqueness/flow}.zig`（5 文件），全部吸收至 `genz/src/analysis/` 对应模块。
- **Track 2（`packages/compiler/src/rx/` 语句遍历与控制流收敛，`DEL_FILES=1`）**：
    - 物理删除 `rx/analysis/program/statements/traversal/call.zig`（`-357L`），吸收进 `traversal/calls/` 与 `linking/call/loop_rows.zx`，并精简 `flow_compile.zig`（`-106L`）、`project/flow.zig`、`project/prepare.zig` 与 `statements.zig`。
- **Track 3（`packages/compiler/src/{zx,backends,library}/` 模块协同自举与泄漏修复）**：
    - 精简 `zx/modules/link/artifact/binding/host.zig`、`project/load/host.zig`、`project/execution/body.zig`、`frontend/module_result.zig`、`library/root.zig` 与 `backends/zig/{library,modules,gateway,state}`，吸收进已有 facade；修复 Wave 153 遗留 `zx/modules/project/execution/entry.zig:86` `origin_arena` 缺失导致的 `test-semantic-cache` 泄漏。

## 3. 本波（Wave 154）Tier 2 验收实测

- **门禁**：`git diff --check` PASS、`check_repo_rules.py` `REPO_RULES=PASS`、`audit_wave.py --base HEAD --wave-gate --check-serve` `AUDIT=PASS POW=PASS`（`PROD_ZIG_NET=-1,054`、`DEL_FILES=6`、`MAX_SINGLE=+39`、`SEED_NET=+0`、`EFF_RX_ZX=+1,443`、`ptrCast=-9`、`op_switch=-1`、`entries=+0`、`serve_procs=0`）。
- **静态与三阶段不动点（最终树，`ReleaseSmall -Dgenerated-partitions=4`）**：`150/150` `.zx`/`.rx` 过 `fmt --check`/`lint`；`stage1` 冒烟 `STAGE1_SMOKE=PASS`（`10.1s`）；clean `wave154-stage2 == wave154-stage3` SHA-256 `2f8447dac5679be73204d3207ec65381388912f9f75e504447f5423873e7d385` + 5 清单 `EXACT_MATCH`。
- **测试矩阵**：最终代码树实跑通过 `core`/`dsl`/`pkgs`/`compiler test`/`cli build+test`、`test-semantic-cache`（0 泄漏）、`test-persistent-cache`（5/5）、`test-module-artifacts` 与 `test-watch-recovery`（1/1）；`entry.zig` 两行 arena 收窄前完整跑通 `packages/test` Batches A–D 全部 29 项套件（含 `test-rx-task-output` 32/32、`test-verification` 74/74、`test-rx-store-paths` 16/16、`test-rx-state-app` 8/8）。

## 4. 下一波（Wave 155）建议执行计划

- **验收等级与硬门禁提示**：
    - 本波切换 **`W2b Phase 2B`**（公开 `visible` `zxc_abi` `CanonicalStruct` + `packages/std/src/**`、`test` 值优先契约 + 清除剩余外部 `toPublic_*`/`fromPublic_*` 包装）涉及公开 ABI，完成后须执行 **Tier 2 里程碑全验**（clean `stage2 == stage3` + 5 清单逐字节一致 + 3 轮冷基准 + Batches A–D 全量回归 + 刷新 `wave155-stage2` 引导器）。
    - 为满足 `--wave-gate`（`PROD_ZIG_NET <= -1,000`、`DEL_FILES >= 2`、`MAX_SINGLE <= +50`，严禁 Zig->Zig 搬运），按 3 条 `--owns` 严格互斥轨道并行派发 3 个 Swarm `neon medium` worker（`CODEX_DELEGATION=off`）：
        - **Track 1（`W2b Phase 2B` 公开 ABI 核心：`packages/genz/src/{zx/types.zig,analysis/types/state/**,analysis/state/{element_storage*,select.rx,queries*},analysis/entry/public/**}`, `packages/std/{interfaces,src}/**`, `packages/test/**`）**：由主控在派单前先审计 `std:fs` 等全部 `@import("zxc_abi")` 调用方与双布局/过渡兼容策略（若切换直接依赖 `stage0` 公开 ABI，则先保 `stage0` 可编过渡或明确分阶段），落地公开 `CanonicalStruct` 值优先输出与去除 `toPublic_*`/`fromPublic_*`。
        - **Track 2（`SH4` `packages/compiler/src/rx/` 正交自举删减轨，目标 `-450..-600L` & `DEL >= 2`）**：吸收并物理删除 `rx/analysis/{store/initializer,store/registry,inference/bindings,inference/objects,inference/nodes}.zig` 或 `flow_compile.zig`/`project/flow.zig` 剩余纯编排至已有 `rx_analysis_facade` / `execution_rx_facade`。
        - **Track 3（`SH2`/`SH3`/`SH4-W4` 正交自举删减轨：`packages/compiler/src/{zx,backends/zig}` 排除 `execution/entry.zig` 与 `genz`，或 `packages/genz/src/zx/{expressions,functions,statements}` 未被 Track 1 占用的子目录，目标 `-450..-600L` & `DEL >= 2`）**：整文件吸收并物理删除目标 `.zig`（严禁碰受保护目录 `analysis/uniqueness/atomic/` 与新增 `entries.zig`/`.store.rx`）。
- **执行纪律**：
    - 开工前先核查 `W2b Phase 2B` 全仓 `zxc_abi` 消费点并定案完整方案后派单；严格遵守 `export ZXC_RESIDENT_GENERATOR=0`、`run_bounded.py`、macOS `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`（`compiler test` 用 `ReleaseSafe`）、及 **180 分钟 / 6 次压缩** 硬上限。
