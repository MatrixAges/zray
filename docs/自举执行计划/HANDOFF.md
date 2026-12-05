# 自举执行交接单（HANDOFF）

> 单文件覆写，不追加流水账。历史波次详情见 [waves/wave-157.md](waves/wave-157.md) 与 [README.md](README.md)。

## 1. 当前最新基线（Wave 157 已验收）

- **阶段铁律（已写入 `AGENTS.md` 与 `docs/user_request.log`）**：
    - **必须先 100% 完成 [todos_diagnosis.md](../todos_diagnosis.md)，全部 `[x]` 前严禁提前启动或夹带 [todos_self_hosted.md](../todos_self_hosted.md) 中的自举删 Zig 任务**。
    - Carbon 诊断整改期门禁使用 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`（返回 `AUDIT=PASS`）；待 `todos_diagnosis.md` 全部 `[x]` 后再切换 `--wave-gate`。
    - 所有 Swarm worker 必须使用 `workspace="inherit"`（严禁 worktree）且严禁在 worker 内运行 `zig build`；全部构建与测试由主控经 `scripts/run_bounded.py` 串行执行。
- **已验收波次**：Wave 157（纯 Carbon 诊断波，完成 `S3-A2` 生产级并发 HTTP Gateway、`S4-C1` `std:http` & `std:child_process` 升级、`S4-C2` `std:url`/`querystring`/`path`/`zlib`/`crypto` 零碎片升级，以及仓库护栏与 `--diagnosis-gate` 收口）。
- **固定 `stage0` 引导器**（登记于 `.zig-cache/.cleanup-keep`）：
    - `.zig-cache/verification-tmp/wave156-stage2/bin/zxc-bootstrap`（SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`）
    - 保留历史基准对比器：`wave146-stage2`、`wave-stage2`、`deepthink-final-stage2`（临时 `wave157-stage1` 已清理）。
- **Wave 157 门禁与回归**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：`AUDIT=PASS`（`EFF_RX_ZX=+2779`, `unref=0`, `bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `commit_fn=+0`, `cg_store=+0`, `op_switch=+0`, `entries=+0`, `SEED_NET=+0`, `extra_wt=0`, `serve_procs=0`, `zig_procs=0`）
    - `check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`
    - `smoke_stage1.py`（`STAGE1_SMOKE=PASS`, `11.1s`）、`compiler` `zig build test`、`cli` `zig build` & `test`、`test-standard-resources`（278 步全过）、`test-gateway`（89/89）、`test-application-json-gateway`（52/52）、`59/59` `.rx`/`.zx` `fmt`/`lint` 及 `test_run_bounded` / `test_repo_rules` 全量通过。

## 2. 下一波优先计划（Wave 158 — 100% 纯 `todos_diagnosis.md`）

严格对照 [todos_diagnosis.md](../todos_diagnosis.md) 前置依赖与并行组，选取 **3 条严格 `--owns` 互斥的纯诊断轨道**（零提前自举删 Zig）：

### 推荐组合 A（解锁 Stage 4B + 清扫 Stage 4C/4D 独立轨道，Tier 1 + Store 套件）

1. **Track 1（`Stage 3A / S3-A1` — `<Store>` 三纪元无锁快照与双缓冲 $O(\text{Live})$ 压缩）**：
    - OWNS: `packages/core/src/memory/arena.zig`, `packages/genz/src/{zx,analysis}/state/**`, `packages/compiler/src/backends/zig/modules.zig`, `packages/test/tests/runtime/store/**`（及 Store 相关测试）。
    - 完成 `S3-A1` 全部 3 子项（`zx.Arena` `{ min_addr, max_addr }` $O(1)$ `contains(ptr)` + 每请求 `request_scratch.reset(256 << 10)`；`StoreCell(T)` + 64B `ReaderSlot` + 增量 `promote_T` + 3 纪元无锁读 + 双缓冲 `evacuate_T`；移除 `storesOwnValues` 禁用门控 + 高并发零泄漏测试）。完成后 **Stage 3 全部 `[x]`** 并解锁 **Stage 4B**！
2. **Track 2（`Stage 4C / S4-C3` 前半 — 标准库核心纯值新模块 `std:time`/`std:crypto` CSPRNG/`std:string`/`std:math`/`std:fs`）**：
    - OWNS: `packages/std/{src,interfaces}/{time,crypto,string,math,fs}*`, `packages/test/tests/standard/resources/**`。
    - 补齐 `S4-C3` 中不依赖 `S4-A1` 递归类型的全部纯值模块（`std:json` 留待 `S4-A1` 完成后补齐）。
3. **Track 3（`Stage 4D / S4-D2` 或 `S4-D3` — `pkgs` 菱形依赖合一与线性化 / `packages/test` 测试合流）**：
    - 候选 A（`S4-D2`）：OWNS `packages/pkgs/**`, `packages/cli/src/package/**`（`ActiveTrack` 区间求交合一、`graph/walk.zx` 消除 `.splice` 线性化、`archive/extract` 小写碰撞检测 + `.verified_sha256`）。
    - 候选 B（`S4-D1`）：OWNS `packages/cli/src/cli/{build/native.zig,watch/**,lint/**,rx/load.zig}`, `packages/lint/**`, `packages/compiler/src/zx/frontend/syntax/program/order/**`。

### 备选路线 B（攻坚 `Stage 2B / Phase 2B-2b + 2B-3` 原子 `CanonicalStruct` 切换 — Tier 2）

- 若决定集中攻坚 `Stage 2B` 唯一剩余项（解锁 `Stage 2C` 与 `Stage 4A` 递归类型/`slice`），建议单波由 3 名 worker 协同按包切分（`genz/src/analysis`、`packages/std` + `packages/cli`、`packages/compiler` + `packages/test`）并跑全量 **Tier 2** 刷新固定 `stage2` 引导器。
