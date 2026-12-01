# 自举接力交接单（固定单文件，每波覆写）

> 本文件仅保留**当前基线**与**下一大波执行计划**，每波提交推送前覆写更新，禁止堆叠流水账。

## 当前已验收基线

- **最新完成波次**：Wave 137（[wave-137.md](waves/wave-137.md)，总表见 [README.md](README.md)；**Tier 2 里程碑全验通过**：三阶段自编译、`8` 清单 + `standard_abi` `20,864` 文件逐字节一致、冷基准 CPU `17.19s` 达标且峰值 RSS `1,769,144,320 B` `< 1.75 GiB`、十项串行套件与 `AUDIT=PASS POW=PASS` 全部通过）
- **固定 Stage 0 引导器**：`.zig-cache/verification-tmp/wave137/stage2/bin/zxc-bootstrap`
    - SHA-256：`9c28d32753f13a4ee54c2dbf9fbf6a7432c395ce58b8b9bd2ed16772a85bdb4e`（`standard_abi.zig`: `21a42949e6b64c9ddb05146237fa3bd2bb16f4d98355b50a138018d6059404ff`）
- **最新关键指标**：
    - 生产 Zig：`+1,050 / −4,264 / 净 −3,214` 行（增删比 `0.2462`，单文件最大净增 `+20`，`seed` 净变 `−434`，物理删除生产 `.zig` `9` 个；有效 RX/ZX 净增 `+3,092`）
    - 独立生成入口：`537`（八份清单按名称去重，较 Wave 136 净减 `9` 个）
    - `@ptrCast` diff 净变：`−28`（`src` 余量：`cli 36 / compiler 405 / genz 180 / core 47 / pkgs 16 / std 3`）
    - 越界口径：`mutable_opaque` `2` / `opaque` `1`（`AtomicRows`）、业务 `.d.zx` 声明 `53`（含 `std` `243`）、RX `host.*` `0`、`.store.rx` `132`（非 CLI `104`）、`void` ZX `160`（授权 `159` / 纯校验 `1` / 越界 `0`）、原子读取 `8`
    - 冷 `main` 三轮中位数：墙钟 `4.71s`，总 CPU **`17.19s`**（较 `17.30s` 目标低 `0.11s`、较 `17.59s` 红线低 `0.40s`），峰值 RSS **`1,769,144,320 B`**（`1.648 GiB < 1.75 GiB`）

## 下一大波目标（Wave 138 — Tier 1 快迭代大波）

### 验证层级声明（尽可能快迭代 · 分层验收）

- **Wave 138–141 = Tier 1 快迭代常规波**（[RULES.md §3.1](../../skills/codex-executor/RULES.md#31-tier-1-fast-track-solo-closeout-default-normal-waves-35-min)，目标串行验收 **3–5 分钟**）：
    1. 每个并发 worker 退出前自跑 `zig ast-check` + 逐文件 `zxc fmt --write "$f"` & `zxc lint "$f"` + `git diff --check`，消灭收口排版返工；
    2. 串行收口必跑 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`（必须 `AUDIT=PASS POW=PASS`）；
    3. 仅改动 `compiler`/`genz`/`core`/`lint` 时复用缓存增量编译 `stage1` → 30s `main.json` 冒烟探活（如需更新钉选 `stage0` 可增量编 `stage2`），**跳过 `stage3`、8 清单 × 3 阶段全对比、3 轮冷基准与 `stage0=""` 种子构建**；
    4. 按改动包精准跑测试（均带 `-Dgenerated-partitions=4` 复用缓存：`compiler test` / `cli test` / `pkgs build`），跳过根 `zig build`、`cli ReleaseSmall`、0 分区 `test-verification` 与 3 个 Store 套件（除非触及 `<Store>` 运行时、公开 ABI 或 CLI 外部命令行为）。
- **Wave 142 = 下一个 Tier 2 里程碑全验波**（[RULES.md §3.2](../../skills/codex-executor/RULES.md#32-tier-2-full-milestone-closeout-every-5-waves-or-runtimeperf-changes-7-steps)，或涉及分配器/性能/Store 运行时重构时提前触发）。

### 6 路 `fast` 并发队列排单（`CODEX_DELEGATION=on` · `CODEX_SPEED_TIER=fast` · `CODEX_CONCURRENT=6`）

先阅读 [ORCHESTRATOR.md](../../skills/codex-executor/ORCHESTRATOR.md) 与 [RULES.md](../../skills/codex-executor/RULES.md)，使用 `run_codex_batch.py start --concurrency 6` + `wait --on change` 一次排入 **8–10 个互不重叠任务**（单波力争净删 `4,000–6,000+` 行 Zig、`DEL_FILES >= 3`、`EFF_RX_ZX >= +3,500`、`RATIO <= 0.22`、`MAX_SINGLE <= 50`、`SEED_NET <= 0`）：

1. **Genz 唯一性与流分析轨道（严禁触碰 `analysis/uniqueness/atomic/`）**：
    - 将 `packages/genz/src/zx/uniqueness/program/{driver,visits}.zig`、`work.zig`、`memo.zig`、`trace.zig`、`identity.zig` 端到端迁入 `packages/genz/src/analysis/uniqueness/` RX/ZX/`<Store>`，争取物理删除剩余非 seed 小文件。
2. **Genz 降级与状态值轨道**：
    - 整文件清零或大步削减 `packages/genz/src/zx/lower.zig`、`types.zig`、`functions/body.zig`、`state_value/{analysis,conversion,element_emission,list,ownership,root}.zig`、`scope.zig`、`scope/reuse.zig`、`entry.zig`、`iteration*.zig` -> `packages/genz/src/analysis/`。
3. **Compiler `rx/` 项目分析与程序降级轨道**：
    - 收口 `packages/compiler/src/rx/analysis/project/{flow,constraints,prepare,contracts}.zig`、`program.zig`、`program/statements.zig`、`flow_compile/`、`inference/types.zig`。
4. **Compiler `backends/zig/` 与 `zx/modules/` 轨道**：
    - 推进 `packages/compiler/src/backends/zig/{library,cache,modules,output}.zig`、`zx/modules/{project,parse_cache,link,native}.zig`、`zx/ir/compare/{function,initializer}.zig` 与失效生成入口退役（`entries.zig`）。
5. **CLI 工程/包管理与命令收口轨道**：
    - 整文件清零优先：`packages/cli/src/package/{store,project,manifest}.zig`、`cli/abi/input.zig`、`cli/library/{analyze,publish}.zig`、`cli/build/native.zig`、`cli/cache.zig`。
6. **CLI 构建状态、Watch 与 RX 宿主收口轨道**：
    - 推进 `packages/cli/src/cli/compilation/{state,emit}.zig`、`cli/rx/{load,collection,execution,preparation/project}.zig`、`cli/project/scopes.zig`、`cli/lint/semantic.zig` 与 `cli/watch/`。

## 收口与交棒纪律

- `AUDIT=PASS POW=PASS` 与 Tier 1 验收全部通过、清理临时产物并更新 `wave-138.md` / `README.md` / `越界写法治理清单.md` / `HANDOFF.md` 后，全量提交（英文 `feat(self-host): ...`，标题与正文**绝不含 `Wave`/`wave`**）并推送 `origin master`，确认零 `--serve` 与零活跃槽位，立即运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 开新会话并停止本会话。
