# 自举执行交接单（HANDOFF）

> 单文件覆写，不追加流水账。历史波次详情见 [waves/wave-158.md](waves/wave-158.md) 与 [README.md](README.md)。

## 1. 当前最新基线（Wave 158 已验收）

- **阶段铁律（已写入 `AGENTS.md` 与 `docs/user_request.log`）**：
    - **必须先 100% 完成 [todos_diagnosis.md](../todos_diagnosis.md)，全部 `[x]` 前严禁提前启动或夹带 [todos_self_hosted.md](../todos_self_hosted.md) 中的自举删 Zig 任务**。
    - Carbon 诊断整改期门禁使用 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`（返回 `AUDIT=PASS`）；待 `todos_diagnosis.md` 全部 `[x]` 后再切换 `--wave-gate`。
    - 所有 Swarm worker 必须使用 `workspace="inherit"`（严禁 worktree）且严禁在 worker 内运行 `zig build`；全部构建与测试由主控经 `scripts/run_bounded.py` 串行执行（重型 `packages/test` 目标建议传 `-j2` 避免触发 12 GB RSS 上限）。
- **已验收波次**：Wave 158（纯 Carbon 诊断波，完成 `S3-A1` `<Store>` 3 纪元无锁快照与双缓冲压缩（**Stage 3 / 3A 全量 `[x]`，解锁 Stage 4B**）、`S4-C3` 前半纯值新模块 `std:time`/`std:math`/`std:crypto` CSPRNG/`std:string`/`std:fs` 扩展，以及 `S4-D2` `pkgs` 菱形依赖区间合一与线性化 + `.verified_sha256` 印记缓存 + `package_store.archive` 测试修复）。
- **固定 `stage0` 引导器**（登记于 `.zig-cache/.cleanup-keep`）：
    - `.zig-cache/verification-tmp/wave156-stage2/bin/zxc-bootstrap`（SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`）
    - 保留历史基准对比器：`wave146-stage2`、`wave-stage2`、`deepthink-final-stage2`（`packages/compiler/zig-out/bin/zxc-bootstrap` 为 Wave 158 增量 `stage1`）。
- **Wave 158 门禁与回归**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：`AUDIT=PASS`
    - `check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`
    - `smoke_stage1.py --timeout 30`（`STAGE1_SMOKE=PASS`, `10.2s`）、`compiler` `zig build test`（`371/371`）、`pkgs` `zig build`、`cli` `zig build` & `test`（`35/35`）、`test-rx-store-runtime`（`65/65` 步）、`test-rx-state-app`（`8/8`）、`test-gateway`（`90/90`）、`test-arena`（`3/3`）、`test-package-manifest`、`test-package-install`、`test-package-archive`、Batch A（`82/82` 步，`84/84` 测试）、Batch B（`79/79` 步）、Batch C `test-library-{link,codec}` + `test-standard-resources`（`312/312` 步，`2908/2908` 测试）及 `./packages/cli/zig-out/bin/zxc` 端到端冒烟全量通过。

## 2. [todos_diagnosis.md](../todos_diagnosis.md) 剩余未勾选项与下一波优先计划（Wave 159）

当前剩余未完项目：`1A`（`S1-A3` 余冷热侧表拆分）、`1B`（`S1-B1` 余按需评估项）、`2B`（`Phase 2B-2b + 2B-3` `CanonicalStruct` 原子切换，解锁 `2C` 与 `4A`）、`2C`、`4A`、`4B`（**已解锁**：`S4-B1` `Map<K,V>`/`Set<K>`、`S4-B2` `<Parallel>` I/O + 无锁 `<Store>` 读 + Chase-Lev）、`4C`（余 `S4-C3` `std:json`，需 `S4-A1`）、`4D`（`S4-D1` CLI/Watch/Fmt/Lint、`S4-D3` 测试合流、终局 `S4-D4`）。

### 推荐方案 A（独立解锁 `Stage 4B` + 独立清理 `Stage 4D`，Tier 1）

3 条严格 `--owns` 互斥的纯诊断轨道：

1. **Track 1（`Stage 4B / S4-B2` — `<Parallel>` 并发 I/O、只读 `$store.*` 放行与 Chase-Lev 工作窃取池）**：
    - OWNS: `packages/core/src/parallel.zig`, `packages/compiler/src/rx/analysis/**`, `packages/genz/src/analysis/{parallel,execution}/**`（具体以实际文件边界为准，核对与 Track 2 不重叠）。
    - 前置 `2A` 与 `3A` 已全部 `[x]`，可安全在 `<Parallel>` 放行 `concurrent == true` 纯值 I/O 与无锁 `$store.*` 读取（严禁 `<Parallel>` 内 `setter={[$store.*]}`），并将全局互斥队列升级为每线程 Chase-Lev 工作窃取队列。
2. **Track 2（`Stage 4D / S4-D1` — CLI 增量构建、`--watch` 事件驱动与 `fmt`/`lint` 单次解析并发化）**：
    - OWNS: `packages/cli/src/cli/{build/native.zig,watch/**,lint/**,rx/load.zig}`, `packages/cli/src/arguments/scan.zx`, `packages/lint/**`, `packages/compiler/src/zx/frontend/syntax/program/order/**`。
3. **Track 3（`Stage 4D / S4-D3` — `packages/test` 测试二进制合流与单进程 Node 批量运行器）**：
    - OWNS: `packages/test/{build.zig,build/**,scripts/**}`（合流约 700+ -> ~15 二进制，消去 `has_side_effects = true` 改 `.ok` 印记，大幅加速后续 `Stage 2B`/`Stage 4` 全量回归与 Tier 2）。

### 备选路线 B（集中攻坚 `Stage 2B / Phase 2B-2b + 2B-3` 原子 `CanonicalStruct` 切换 — Tier 2）

- 若先拿下 `Stage 2B` 唯一剩余项以解锁 `Stage 2C` 与 `Stage 4A`（名义递归类型/`std:json`/`slice` 融合），建议单波由 3 名 worker 协同按包切分（`genz` / `std`+`cli` / `compiler`+`test`），完成后跑全量 **Tier 2** 三阶段自编译与全回归并刷新固定 `stage2` 引导器。
