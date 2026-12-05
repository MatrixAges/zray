# 自举执行交接单（HANDOFF）

> 单文件覆写，不追加流水账。历史波次详情见 [waves/wave-159.md](waves/wave-159.md) 与 [README.md](README.md)。

## 1. 当前最新基线（Wave 159 已验收）

- **阶段铁律（已写入 `AGENTS.md` 与 `docs/user_request.log`）**：
    - **必须先 100% 完成 [todos_diagnosis.md](../todos_diagnosis.md)，全部 `[x]` 前严禁提前启动或夹带 [todos_self_hosted.md](../todos_self_hosted.md) 中的自举删 Zig 任务**。
    - Carbon 诊断整改期门禁使用 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`（返回 `AUDIT=PASS`）；待 `todos_diagnosis.md` 全部 `[x]` 后再切换 `--wave-gate`。
    - 所有 Swarm worker 必须使用 `workspace="inherit"`（严禁 worktree）且严禁在 worker 内运行 `zig build`；全部构建与测试由主控经 `scripts/run_bounded.py` 串行执行（重型 `packages/test` 目标建议传 `-j2` 避免触发 12 GB RSS 上限）。
- **已验收波次**：Wave 159（纯 Carbon 诊断波，完成 `S4-B2` `<Parallel>` 并发 I/O + 无锁只读 `$store.*` 放行 + Chase-Lev 工作窃取池、`S4-D1` 流式 Blake3 / `.zxc/build` 16 项 LRU / `kqueue`+`inotify` 事件驱动 `--watch` / 单次 `checkAndFormatSource` 与 $O(T)$ 排版预计算 / 并发批处理 `fmt`+`lint`，以及 `S4-D3` `packages/test` 入口合流与 `batch_node_runner.mjs` `.ok` 印记化；并顺手根治 `project/execution/entry.zig` 返回 `result.arena` 未刷新导致的空 `return` 10,728B 泄漏、`wasm32` 纪元字段位宽及 `simd` `scratch` 声明回归）。
- **固定 `stage0` 引导器**（登记于 `.zig-cache/.cleanup-keep`）：
    - `.zig-cache/verification-tmp/wave156-stage2/bin/zxc-bootstrap`（SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`）
    - 注意：下游 `pkgs`/`cli`/`test` 目标因 `--standard-abi` 已包含 `timeout_ms`/`max_redirects`，验证须以新编 `packages/compiler/zig-out/bin/zxc-bootstrap`（`stage1`）为 `-Dstage0`；待下个 **Tier 2** 里程碑刷新固定 `stage2` 后再统一指针。
- **Wave 159 门禁与回归**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：`AUDIT=PASS`
    - `check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`
    - `smoke_stage1.py --timeout 30`（`STAGE1_SMOKE=PASS`, `10.2s`）、`compiler` `zig build test`（`378/378`）、`pkgs` `zig build`（`7/7`）、`cli` `zig build test`（`35/35`）& `zig build`（`69/69`）、`test-frontend`（`6693/6693` 零泄漏）、`test-{generation-runtime,watch-recovery,watch-headers,contracts,type-validation,rx-parallel-inference}`（`99/99` 步、`106/106`）、`test-{persistent-cache,watch-library,package-{http,archive,manifest},simd-semantics,napi-bindings,napi-protocol,wasm-protocol}`（`82/82` 步）及真实 CLI 端到端冒烟全部通过（`entry.zig` 2 行修改前亦通过 `test-gateway`/`test-rx-state-app`/`test-rx-parallel`/`test-rx-parallel-floating` `1043/1043` 步与 `test-arena` `30/30` 步）。

## 2. [todos_diagnosis.md](../todos_diagnosis.md) 剩余未勾选项与下一波优先计划（Wave 160）

当前剩余未完项目：`1A`（`S1-A3` 余冷热侧表拆分）、`1B`（`S1-B1` 余按需评估项）、`2B`（`Phase 2B-2b + 2B-3` `CanonicalStruct` 原子切换，解锁 `2C` 与 `4A`）、`2C`、`4A`、`4B`（余 `S4-B1` 内建 `Map<K,V>`/`Set<K>`）、`4C`（余 `S4-C3` `std:json`，需 `S4-A1`）、`4D`（仅余终局 `S4-D4`）。

### 推荐方案 A（集中攻坚 `Stage 2B / Phase 2B-2b + 2B-3` 原子 `CanonicalStruct` 切换 — Tier 2 里程碑波）

1. 当前 `Stage 3` 已完结，`Stage 4D` 的 CLI/Watch/Test 合流（`D1`–`D3`）亦已全部 `[x]`，正是以 **Tier 2** 波集中收口 **`Stage 2B` 唯一剩余项（`Phase 2B-2b + 2B-3`）** 的最佳窗口，从而正式解锁 **`Stage 2C`** 与 **`Stage 4A`**（名义递归类型/`std:json`/切片融合）：
    - 按包严格 `--owns` 切分 3 名 Swarm worker（`workspace="inherit"`，worker 内禁止 `zig build`）：
        - Worker 1：`packages/genz`（`CanonicalStruct` 平铺字段描述符与访问代码生成收口）
        - Worker 2：`packages/std` & `packages/cli`（对接新统一结构体布局的宿主/标准库适配器）
        - Worker 3：`packages/compiler` & `packages/test`（`IR`/类型布局契约与测试适配）
    - 完成后按 **Tier 2** 里程碑执行：清缓存三阶段自编译（`stage1 == stage2 == stage3`）、全量回归（并单独补全 `test-runtime` / `test-rx-store-runtime` / `test-rx-parallel-floating` 独立分批全跑）、3 轮冷基准对比并刷新 `.zig-cache/verification-tmp/` 固定 `stage2` 引导器（彻底解决 `wave156-stage2` 缺少新 `standard-abi` 字段的历史遗留）。

### 备选路线 B（Tier 1 独立并进：`S4-B1` `Map<K,V>`/`Set<K>` + `S1-A3`/`S1-B1` 剩余前端收口）

- 若本波优先保留增量节奏，可先派 2–3 条正交轨道推进 `S4-B1`（内建不可变 `Map<K,V>` / `Set<K>` 前端类型 + `ZxMap` 唯一性分析与 COW，已在 Wave 158 解锁）、`S1-A3`（`control_table` 冷热侧表分离）与 `S1-B1`（分析器剩余按需评估项），同步独立分批补齐 `test-runtime` 与 `test-rx-store-runtime` 完整通过证明。
