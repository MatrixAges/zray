# Goal Session Handover (`HANDOFF.md`)

## 1. 当前定位与最新基线

- **最新提交**：`master`（Stage 2B Phase 2B-3 彻底收官、`S2-C2` 错误集/SIMD 推进、W161 性能与内存退化根治、以及 `smoke_stage1.py` RSS/墙钟硬红线门禁落地）。
- **固定可用引导器（`.zig-cache/.cleanup-keep` 已登记）**：
    - **最新 Stage 2 引导器**：`.zig-cache/verification-tmp/wave162-stage2/bin/zxc-bootstrap`（SHA-256: `da7408c756fe02f7536a16024cada78f9d4c28f81f59593994ea51d44f7834f7`，`16,664,176 B`，已验证 `stage2 == stage3` 与 5 清单 `12,360` 文件逐字节一致；`main.json` 3 轮冷构建中位数 `17.91s wall / 60.13s CPU / 2.78 GB RSS`，较 W161 下降 `-4.20s` wall、`-32.3s` CPU、`-2.73 GB` RSS）
    - **性能对比固定基线**：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（`main.json` `8.01s / 22.1s CPU / 0.93 GB RSS`）
- **阶段判定**：当前仍处于 **Carbon 诊断整改期（[todos_diagnosis.md](../todos_diagnosis.md) Stage 0/1/2A/3 已 `[x]`，Stage 2B 仅余 P0 内部 `*const` ABI 性能/内存方案调整，随后进入 Stage 2C 与 Stage 4A/4B/4C/4D；未全部 `[x]` 前严禁提前启动 [todos_self_hosted.md](../todos_self_hosted.md) 自举删 Zig 任务）**，收口门禁继续使用 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`。

## 2. [todos_diagnosis.md](../todos_diagnosis.md) 下波首选切轨方案（下波专注 P0 止血封关，不与新功能混做）

**#1 P0 阻断任务（最高优先级，先彻底解决再推进 Stage 2C/4A）**：

- **轨道 P0（Stage 2B 内部 `*const` ABI 方案调整/回退 — `packages/genz/src/analysis/{functions/body/execute/resolve_types.zx,access/reference.zx,invocation,entry/public,types/layout.zx,iteration/workflow/execute/flow_model.zx}`）**：
    - 依据用户硬规则（“出现时间与 RSS 大幅退化说明实现方案有问题，必须回退调整”），修正 `220afc077` 将全仓 3,934 个内部 `call()`（9,797 处调用点，从 93.6% `*const` 掉到 0%）与大结构体一律按值传参导致的严重退化：
        1. 保持外部/原生 `.d.zx` 与 `executeIn` 公开边界值优先 `CanonicalStruct`（或按需回退过度按值化），为所有内部大结构体 `call()` / `callValue()` / `executeValue()` 恢复 `*const T` 借用传参（`resolve_types.zx` + `access/reference.zx` `in.*` + `invocation/`），并为 `TaggedUnion` 入口实现保容 `executeValue`（解锁 `execution_rx_facade` 安全转 `TaggedUnion`）；
        2. 顺手修复 `types/layout.zx`（$O(N^2)$ `cap = 0` `Layout[]` `push`）与压缩 `flow_model.zx` `LowerLoop` 40 KB 16 字段 `Continuation`；
        3. 验收标准：`main.json` 压回 `wave146`/`wave160` 量级（`ps` 峰值 `~600–700 MB`、`ru_maxrss < 1.0 GB`、墙钟 `< 10s`），随后将 `scripts/smoke_stage1.py` 默认红线收紧至 `--max-rss-mb 1200 --max-wall-s 12.0`，勾选 Stage 2B 全部 `[x]` 并刷新固定 `stage2` 引导器！

以下正交诊断轨道留作 **P0 压回基线并刷新引导器后的后续波次候选**（每波严控 2–3 轨，本波勿混做）：

1. **轨道 A（`S2-C2` 余项 — `packages/core/src/error_effects/` + `packages/genz/src/analysis/{bounds,collections,transform}/`）**：
    - 补齐 `ErrorInternBitset` 精确有限错误集格推导；新增 `genz/src/analysis/bounds/prove.zx` 支配区间/归纳变量 BCE 与全安全函数剥离 `ErrorSet!`；打通独占 `.filter` / 同尺寸 `.map` / 独占 `.splice` 原地算子。
2. **轨道 B（`S2-C3` — `packages/genz/src/analysis/uniqueness/` + `packages/genz/src/zx/uniqueness/`）**：
    - `uniqueness/order/store_interference.zx` 改为 `write_prefix` 前缀和 $O(1)$ 区间减法；`uniqueness/state/` 细化 `PlaceKey(symbol, field_idx, kind)` 一层分离字段所有权；推进单趟 DAG 参数化唯一性摘要 `Summary(f)`。
3. **轨道 C（`S4-A1` — `packages/compiler/src/zx/analysis/semantic/` + `packages/genz/src/zx/types.zig`）**：
    - `semantic/resolving/name.zx` 两阶段名义类型预注册 + `validation/children.zx` 放宽至 `child < table.count()`；新增 `semantic/types/validation/value_cycles.zx` Tarjan SCC 值环检测（放行 `List(T)` 截断的 `JsonValue`/`AstNode`/`Tree`）。
4. **轨道 D（`S4-A2` — `packages/compiler/src/zx/analysis/analyzer/` + `packages/cli/src/cli/lint/`）**：
    - 落地零拷贝 `array.slice(start, end)` / `string.slice(startByte, endByte)`、循环内独占字符串拼接原地 `zxReserveExclusive` 融合与 `--warn-loop-copy` 诊断。
5. **轨道 E（`S2-C1` + `~600–700 MB ps` / `< 1.0 GB maxrss` / `< 10s` 墙钟后半程根治 — `packages/genz/src/analysis/{types/layout.zx,entry/public,iteration/workflow/execute/flow_model.zx,iteration}` + `packages/genz/src/node/builder.zig`）**：
    - 将 `main.json` 从当前 `2.78 GB / 17.91s` 继续压回 `wave146` 量级（目标 `ps` RSS `~600–700 MB`、`ru_maxrss < 1.0 GB`、墙钟 `< 10s`，对齐 `wave146-stage2` 实测 `612 MB ps / 900 MiB maxrss / 8.01s`）：（1）修复 `types/layout.zx`（与 `facts.collect` 同源的 $O(N^2)$ `cap = 0` `Layout[]` `push`）；（2）在 `entry/public` + `functions/body/execute/resolve_types.zx` + `access/reference.zx` 落地 `TaggedUnion` 的 `*const Input` 借用与保容 `executeValue`（解锁 `execution_rx_facade` 安全转 `TaggedUnion`）；（3）压缩 `flow_model.zx` `LowerLoop` `40 KB` 16 字段 `Continuation`；并推进 `S2-C1` 三趟线性中端优化。

## 3. Swarm 协作与构建测试硬红线（务必遵守）

1. **Swarm 配置**：`CODEX_DELEGATION=off`，默认并发 **2–3 个**（上限 **3 个**）`neon medium` worker，全员 `workspace="inherit"`（严禁 worktree）；worker **严禁运行 `zig build`**（仅 `zig ast-check`/`zxc fmt --write`/`zxc lint`/`git diff --check`）；全部构建与测试由主控串行经 `python3 scripts/run_bounded.py` 执行并设置 `export ZXC_RESIDENT_GENERATOR=0`；集成期少量编译/接口胶水错误由主控直接快速修复，避免反复派回 worker 乒乓。
2. **Tier 1 快验默认（仅关键关口跑 1 次 Tier 2 全验）**：常规波增量编 `stage1`（`-Doptimize=ReleaseSmall -Dstage0=../../.zig-cache/verification-tmp/wave162-stage2/bin/zxc-bootstrap -Dgenerated-partitions=4`）+ `python3 scripts/smoke_stage1.py`（自动校验 `max_rss <= 3400MB` 与 `wall <= 25s`）+ 精准包测，严禁中途反复清缓存重跑 3 阶段全编。
3. **三条性能防退化红线**：（1）禁新增 ≥20 个大可选结构体按值平铺的巨型 facade（用分组 `TaggedUnion` 或 `.zx` 导出桶；宿主驱动的 `ZxSlice` 状态机如 `execution_rx_facade` 在 `entry/public` 未对 `TaggedUnion` 生成保容 `executeValue` 前禁止转为 `TaggedUnion`）；（2）大循环内正在写入的数组传入内层 `loop` 必须 `return` 回传，严禁触发 `zx_weaken` 清零 `.cap = 0`；（3）`entries.zig` `.path =` 净变必须 `<= 0`。
4. **基线既有失败清单（勿误诊为回归）**：
    - `test-store-reclamation`（`owned.zig` 4/13, 12/13, 13/13; `borrowed.zig` 2/4; `failure.zig` 3/4, 4/4）、`test-compiled-packages`、`test-native-value-boundary`、`test-function-analysis`、`test-list-range`、`test-modular-loop`、`test-loop-call-origins`。
