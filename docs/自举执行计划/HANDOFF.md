# 自举执行交接单（HANDOFF）

> 单文件覆写，不追加流水账。历史波次详情见 [waves/wave-155.md](waves/wave-155.md) 与 [README.md](README.md)。

## 1. 当前最新基线（Wave 155 已验收并推进）

- **已验收波次**：Wave 155（Tier 2 全量里程碑验收通过，完成 `W2b Phase 2B-1` 与 `compiler/{rx,inputs,build/resident,library,backends}` 正向自举）。
- **固定 `stage0` 引导器**（登记于 `.zig-cache/.cleanup-keep`）：
    - `.zig-cache/verification-tmp/wave155-stage2/bin/zxc-bootstrap`（SHA-256 `1dbe82ba1dfe14ffe027ea6c2199096eac9723f4b5ad1fa287354abeff192140`）
    - 保留历史基准对比器：`wave146-stage2`、`wave-stage2`、`deepthink-final-stage2`（`wave154-stage2` 与临时 `wave155-stage1`/`wave155-stage3`/验证缓存已清理）。
- **三阶段固定点与清单校验**：
    - clean-cache `wave155-stage2 == wave155-stage3`（SHA-256 完全一致，`FIXED_POINT=EXACT`）。
    - 5 清单（`collections` 73 / `execution` 3,935 / `growth` 131 / `host` 219 / `main` 7,754）共 `12,112` 生成文件 `stage2 == stage3` 逐字节一致。
- **冷 `main.json --partitions 4` 3 轮交错基准中位**：
    - `wave146-stage2`：`real=7.96s` / `user=18.96s` / `sys=3.03s`（`infer 3493ms / emit 3627ms / write 311ms`）
    - `wave155-stage2`：`real=8.84s` / `user=23.61s` / `sys=3.43s`（`infer 3784ms / emit 4129ms / write 362ms`；墙钟 `+0.88s` 容差内，CPU 累计 `+4.65s` 超过 3s 红线，须在下波 `Phase 2B-2` 收口后单独排查或开性能波定位）。
- **最终代码树门禁与回归**：
    - `audit_wave.py --base HEAD --wave-gate --check-serve`：`AUDIT=PASS POW=PASS`（`PROD_ZIG: +612 -1691 NET=-1079`, `DEL_FILES=2`, `MAX_SINGLE=+12`, `SEED_NET=+0`, `EFF_RX_ZX=+80`, `ptrCast=-3`, `commit_fn=+0`, `cg_store=+0`, `op_switch=+0`, `entries=+0`, `serve_procs=0`）
    - `check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`
    - `core` / `dsl` / `pkgs` / `compiler` / `cli`、`47/47` `.zx`/`.rx` `fmt`/`lint` 及 `packages/test` 34 项目标全部通过。

## 2. 下一波优先计划（Wave 156）

### 主攻路线：`W2b Phase 2B-2` + 双正交自举轨（Tier 2 引导器切换波）

1. **Track 1（`S2-B1` / `S2-B2` `Phase 2B-2` — `packages/genz`, `packages/std`, `packages/cli`, `packages/compiler/src/backends/hardware/root.zig`, `packages/test`）**：
    - 完成 [todos_diagnosis.md](../todos_diagnosis.md) `Phase 2B-2`：
        - 在 `packages/genz/src/analysis/` 解除 native 边界装箱与 `visible` `.inlined` 禁令（`frozen.zx`、`boundaries.zx`、`element_storage.zx`、`entry/public` 等），补齐 `Abi <-> View` 转换；
        - 将 `.d.zx` 原生声明边界、`zxc_abi.native.<mod>` 与 `zxc_abi.layouts.<mod>` 统一切换为值优先 `CanonicalStruct`（目标 `abi.native.<mod>.T == abi.layouts.<mod>.T`），保持 `Phase 2B-3` 125+ 内部 `generated_*_facade.executeIn`（`entry/public` `*const zx_type_*`）向后兼容；
        - 同步切换 `packages/std/src/**`、`genz/src/zx/`、`.d.zx` 宿主（`cli/src/**`、`backends/hardware/root.zig`）及 `packages/test` 受影响外部 ABI 断言。
2. **Track 2 & Track 3（两条严格 `--owns` 互斥的正交自举轨，对照 [todos_self_hosted.md](../todos_self_hosted.md)）**：
    - 开工前实盘盘点候选目录并划定互不重叠 `--owns`（零修改 `entries.zig` 与 `compiler/genz .store.rx`，绕开 `genz/src/analysis/uniqueness/atomic/` 与 Track 1 触及目录）：
        - 候选 A：`packages/compiler/src/rx/` 剩余纯 `.zig` 逻辑及 `build/resident/{files,modules,state,service}.zig` / `inputs/{resident,generation}.zig` 状态与缓存调度；
        - 候选 B：`packages/compiler/src/zx/{modules,analysis,ir}/`、`backends/zig/{output,cache,modules}.zig` 或 `packages/dsl/src/` 可物理删除的纯 `.zig` 子模块，确保合波满足 `PROD_ZIG_NET <= -1,000`、`DEL_FILES >= 2`、`MAX_SINGLE <= +50`、`SEED_NET <= 0`。
3. **验收要求（Tier 2 强制）**：
    - 因 `Phase 2B-2` 改变 `zxc_abi.native`/`layouts` ABI 并更新 `packages/std/src/**`，本波收口须过全量 Tier 2（clean `wave156-stage1 -> stage2 == stage3` + 5 清单对照 + 3 轮冷 `main.json` 基准（含累计 CPU `+4.65s` 定位或归因）+ `core`/`dsl`/`pkgs`/`compiler`/`cli` + `packages/test` Batches 0 & A–D），并刷新 `.zig-cache/.cleanup-keep` 钉选 `wave156-stage2`。
