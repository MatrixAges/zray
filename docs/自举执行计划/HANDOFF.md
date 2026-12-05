# 自举执行交接单（HANDOFF）

> 单文件覆写，不追加流水账。历史波次详情见 [waves/wave-156.md](waves/wave-156.md) 与 [README.md](README.md)。

## 1. 当前最新基线（Wave 156 已验收并推进）

- **已验收波次**：Wave 156（Tier 2 全量里程碑验收通过，完成 `W2b Phase 2B-2a` 与 `genz/zx`、`compiler/zx/modules` 正向自举）。
- **固定 `stage0` 引导器**（登记于 `.zig-cache/.cleanup-keep`）：
    - `.zig-cache/verification-tmp/wave156-stage2/bin/zxc-bootstrap`（SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`）
    - 保留历史基准对比器：`wave146-stage2`、`wave-stage2`、`deepthink-final-stage2`（`wave155-stage2` 与临时 `wave156-stage1`/`wave156-stage3`/验证缓存已清理）。
- **三阶段固定点与清单校验**：
    - clean-cache `wave156-stage2 == wave156-stage3`（SHA-256 完全一致，`FIXED_POINT=EXACT`）。
    - 5 清单（`collections` 73 / `execution` 3,942 / `growth` 131 / `host` 219 / `main` 7,749）共 `12,114` 生成文件 `stage2 == stage3` 逐字节一致。
- **冷 `main.json --partitions 4` 3 轮交错基准中位**：
    - `wave146-stage2`：`real=7.94s` / `user=18.96s` / `sys=2.87s`（`infer 3485ms / emit 3632ms / write 296ms`）
    - `wave156-stage2`：`real=9.37s` / `user=24.41s` / `sys=3.23s`（`infer 3875ms / emit 4586ms / write 331ms`；单波较 `wave155-stage2` `+0.53s` 墙钟 / `+0.80s` CPU 处 1s 容差内，相对固定基线 `wave146-stage2` 累计 CPU `+5.45s`，须在 `W2b` 完结后单开性能调优波集中定位与回收）。
- **最终代码树门禁与回归**：
    - `audit_wave.py --base HEAD --wave-gate --check-serve`：`AUDIT=PASS POW=PASS`（`PROD_ZIG: +797 -1856 NET=-1059`, `DEL_FILES=2`, `MAX_SINGLE=+36`, `SEED_NET=+0`, `EFF_RX_ZX=+363`, `ptrCast=-17`, `commit_fn=+0`, `cg_store=+0`, `op_switch=-1`, `entries=+0`, `serve_procs=0`）
    - `check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`
    - `core` / `dsl` / `pkgs` / `compiler` / `cli`、`57/57` `.rx`/`.zx` `fmt`/`lint` 及 `packages/test` 34 项目标全部通过。

## 2. 下一波优先计划（Wave 157）

### 主攻路线：`W2b Phase 2B-2b + 2B-3` 原子 `CanonicalStruct` 切换 或 `W2b` 性能调优 + 双正交自举轨

1. **Track 1（`W2b Phase 2B-2b + 2B-3` — 见 [todos_diagnosis.md](../todos_diagnosis.md)）**：
    - 原子统一切换 `.d.zx` 原生边界、`zxc_abi.native.<mod>`、`zxc_abi.layouts.<mod>` 与 `entry/public` `generated_*_facade.executeIn` 为单一值优先 `CanonicalStruct`（`abi.native.<mod>.T == abi.layouts.<mod>.T`），同步在 `element_storage.zx` 解除 `!visible_row`、在 `frozen.zx` 解除 `!built`，并同步迁移 `packages/std/src/**`、`genz/src/zx/`、`cli/src/**`、`backends/hardware/root.zig`、全仓 125+ 处 `executeIn` 调用方及 `packages/test`（注意利用 `wave156` 已落地的 `core/memory` + `core/columns` + `genz/zx` 编译期双兼容保持 `stage0 -> stage1` 引导兼容，且严守 `MAX_SINGLE <= +50`）。
    - 若评估原子切换跨度过大需前置收口，亦可先单开 **性能调优波** 定位并回收 `wave146-stage2 -> wave156-stage2` 累计 CPU `+5.45s`（重点剖析 `emit 3632ms -> 4586ms` 与 `infer 3485ms -> 3875ms`），再推进 `Phase 2B-2b + 2B-3`。
2. **Track 2 & Track 3（两条严格 `--owns` 互斥的正交自举轨，对照 [todos_self_hosted.md](../todos_self_hosted.md)）**：
    - 严禁修改 `entries.zig`、`.store.rx`（`compiler`/`genz`）与 `genz/src/analysis/uniqueness/atomic/`，确保合波满足 `PROD_ZIG_NET <= -1,000`、`DEL_FILES >= 2`、`MAX_SINGLE <= +50`、`SEED_NET <= 0`：
        - 候选 A：`packages/genz/src/zx/` 剩余可整文件删除子模块（如 `zx/iteration/execution/frame.zig`、`zx/uniqueness/{root,ahead,memo/table}.zig`、`zx/expressions/{requests,operand}.zig`、`zx/state_value/`、`zx/node/`）；
        - 候选 B：`packages/compiler/src/zx/modules/`、`packages/compiler/src/backends/zig/` 或 `packages/compiler/src/rx/` 剩余纯逻辑宿主与可退役文件。
3. **验收要求**：
    - 涉及 `genz` ABI / `packages/std` 改动或性能基准回收时跑全量 **Tier 2**（clean 3-stage `stage2 == stage3` + 5 清单对照 + 3 轮冷 `main.json` 基准 + 全仓 34 项 `packages/test` 目标）并刷新 `.zig-cache/.cleanup-keep`。
