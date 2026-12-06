# Goal Session Handover (`HANDOFF.md`)

## 1. 当前定位与最新基线

- **最新提交**：即将推至 `master`（Wave 161：Carbon 诊断期 `Stage 2B Phase 2B-2b + 2B-3` `CanonicalStruct` 单一值优先 ABI 原子统一切换与 Tier 2 全量验收）。
- **固定可用引导器（`.zig-cache/.cleanup-keep` 已登记）**：
    - **最新 Stage 2 引导器**：`.zig-cache/verification-tmp/wave161-stage2/bin/zxc-bootstrap`（SHA-256: `07a41c52385724077fbb1513ab30eb3c6cbce52b87f1ceb7f6389f6043c52a7f`，已验证 `stage2 == stage3` 与 5 清单 12,342 文件逐字节一致）
    - **性能对比固定基线**：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（`main.json` 中位冷构建 `8.19s / 900MB RSS`；相对 `wave161-stage2` `22.11s / 5.51GB RSS`）
- **阶段判定**：当前仍处于 **Carbon 诊断整改期（[todos_diagnosis.md](../todos_diagnosis.md) 尚余项，未全部 `[x]` 前严禁提前启动 [todos_self_hosted.md](../todos_self_hosted.md) 自举删 Zig 任务）**，收口门禁继续使用 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`。

## 2. [todos_diagnosis.md](../todos_diagnosis.md) 剩余未完成项与下波首选切轨方案

- `Stage 2B` 仅余 1 项收尾（前置 `Phase 2B-2b + 2B-3` 与 `wave161-stage2` 刷新已完成）：
    - **首优先项（`Phase 2B-3 收尾` + 性能回吐定位）**：
        1. 基于已固定的 `wave161-stage2` 引导器，彻底退役 `core` / `std` / `genz` / `compiler` 中的 `stage0` `*const` 兼容包装（含 `packages/std/src/abi.zig` 中临时 `ptrOrVal` / 双兼容桥接），验证 `abi.native.<mod>.T == abi.layouts.<mod>.T` 且无双布局遗留，勾选 `Stage 2B`（L178/184/191 `[x]`）。
        2. **同步排查 `wave161-stage2` 冷构建性能回吐（`emit 4.8s -> 13.7s`、`infer 4.0s -> 7.0s`、`RSS 3.9GB -> 5.5GB`）**：重点审查值优先 `CanonicalStruct` 在生成 Zig 代码、IR 节点值传递及 `zxc-bootstrap` 内部热点（如 `core/columns.zig`、`genz` 按值复制 vs `*const` 借用传参边界）是否引入大规模大结构体按值复制。
    - 其余待办顺序：
        - `Stage 2C`（前端/分析层零拷贝：按需与 `S4-B1`/`Stage 2B` 性能归因协同，降低前端大对象拷贝与峰值 RSS）
        - `Stage 4A` (`S4-A1` 生成器单向无副作用化、`S4-A2` 删除旧 `d.zx`/`entries.zig` 兼容桥)
        - `Stage 4B` (`S4-B1` IR Arena + SoA + `StringInterner` + 按需加载 — 前置 Stage 1/2/3 `[x]`)
        - `Stage 4C/4D` (`S4-C3` 剩余 `std:json` 高性能定长优化 + `S4-D4` 高杠杆原语收官刷引导器)

## 3. Swarm 协作与构建测试注意事项（务必遵守）

1. **Swarm 配置**：`CODEX_DELEGATION=off`，按新版 [AGENTS.md](../../AGENTS.md) 与 [swarm-orchestrator/SKILL.md](../../skills/swarm-orchestrator/SKILL.md) 使用 Antigravity 原生 `swarm`（并发 **3–6 个**正交 worker，`workspace="inherit"` 严禁 worktree，派单前钉死共享 `.zx` 契约与互斥 `--owns`）。
2. **构建隔离**：worker **严禁运行 `zig build`**（仅 `zig ast-check`、`zxc fmt --write`、`zxc lint`、`git diff --check`）；所有 `zig build` 与测试由主控串行经 `python3 scripts/run_bounded.py` 执行，且必须设置 `export ZXC_RESIDENT_GENERATOR=0` 防止 `--serve` 残留。
3. **Zig 0.17.1 macOS 坑位与 `-Dstage0=`**：
    - `packages/compiler` 与链接 `compiler` 的 `packages/test` 目标使用 `-Doptimize=ReleaseSafe` 或 `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`（避开 `-Doptimize=Debug` 链接 SEGV）。
    - `bootstrap-stage` 构建 `stage1` 请显式传 `-Dstage0=/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/wave161-stage2/bin/zxc-bootstrap`（勿回退原始陈旧 seed）。
4. **基线既有失败清单（请勿在无关波次误诊为回归）**：
    - `test-store-reclamation`：`owned.zig` (4/13, 12/13, 13/13), `borrowed.zig` (2/4), `failure.zig` (3/4, 4/4)（`tryEvacuate` 既有 `SwallowedOutOfMemoryError`）
    - `test-compiled-packages`（`$store.zig` FileNotFound）、`test-native-value-boundary`（`native_value.zig` 缺失）、`test-function-analysis`、`test-list-range`（`every/*/cases.zx` 样式）、`test-modular-loop`、`test-loop-call-origins`（Stage 2A `1.5x` 增长策略差异）。
