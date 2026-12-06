# Goal Session Handover (`HANDOFF.md`)

## 1. 当前定位与最新基线

- **最新基线**：`master`（已清理偏航会话半成品、修齐 `scripts/verify_tier1.py` 全步骤 `-Dgenerated-partitions=4` 与 `ReleaseSmall` 缓存复用，并收紧 `scripts/smoke_stage1.py` 默认硬门禁至 `<= 1200 MB RSS / <= 12s wall / <= 13 MB bin`）。
- **固定可用引导器（`.zig-cache/.cleanup-keep` 已按顺序登记，切勿颠倒或误删）**：
    - **Line 1 — 当前可用 `stage0` 引导器**：`.zig-cache/verification-tmp/wave163-stage2/bin/zxc-bootstrap`（当前唯一存留的 post-Phase-2B-3 可编译 `HEAD` 引导器，**严禁在刷新出达标新 `stage2` 前删除**）
    - **Line 2 — 不可变性能对比固定基线（仅用于基准对照，不可作 `stage0`）**：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（`main.json` `8.01s wall / 22.1s CPU / 0.93 GB maxrss / 9.72 MB bin`）
- **阶段判定**：当前仍处于 **Carbon 诊断整改期（[todos_diagnosis.md](../todos_diagnosis.md) Stage 0/1/2A/3 已 `[x]`，Stage 2B 仅余 P0 内部 `*const` ABI 性能/内存恢复；未全部 `[x]` 前严禁提前启动 [todos_self_hosted.md](../todos_self_hosted.md) 自举删 Zig 任务）**，收口门禁继续使用 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`。

## 2. 本波唯一任务：纯粹的 P0 ABI 性能/内存/体积恢复波（严禁夹带任何其他轨道！）

> [!CAUTION]
> **铁律**：本波只做 P0 止血封关，**严禁夹带任何新功能（Stage 2C/4A/4B）或无关删行任务**；**严禁调宽 `scripts/smoke_stage1.py` 默认红线（`1200 MB / 12s / 13 MB`）或使用 `--allow-perf-regression`**；**严禁将 `15s / 1536 MB` 这类半成品当作“已完成”提交或刷新 `stage2`**！

- **轨道 P0（Stage 2B 内部 `*const` ABI 恢复与体积/内存根治 — `packages/genz/src/analysis/{functions/body/execute/resolve_types.zx,access/reference.zx,invocation,entry/public,types/layout.zx,iteration/workflow/execute/flow_model.zx}`、`packages/core/src/{facade.zig,facade_view.zig}`）**：
    1. **恢复内部大结构体 `*const T` 借用传参**：保持外部 `.d.zx` 与 `executeIn` 公开边界值优先 `CanonicalStruct`，为所有内部 `call()` / `callValue()` / `executeValue()` 恢复 `*const T` 借用传参（`resolve_types.zx` + `access/reference.zx` `in.*` + `invocation/`），并为 `TaggedUnion` 入口实现保容 `executeValue`（解锁 `execution_rx_facade` 安全转 `TaggedUnion`）；若 `220afc077` 中某项内部按值化仍导致体积/拷贝膨胀无法消除，直接干净回退对应内部部分。
    2. **根治已知热点**：修复 `types/layout.zx`（$O(N^2)$ `cap = 0` `Layout[]` `push`），压缩 `flow_model.zx` `LowerLoop` 40 KB 16 字段 `Continuation`。
    3. **硬性退出验收标准（全部达标才允许进入 Tier 2 与提交）**：
        - 先用增量 `stage1`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=../../.zig-cache/verification-tmp/wave163-stage2/bin/zxc-bootstrap`）直接跑 `python3 scripts/smoke_stage1.py`（**默认参数**，不加 `--allow-perf-regression`）：**必须同时满足 `wall <= 12.0s`、`max_rss <= 1200 MB`、`bin <= 13.0 MB`（`STAGE1_SMOKE=PASS`）**！
        - 未达标前禁止跑 3 阶段 Tier 2 全编；集中用 Swarm 并发定位剩余 wall / RSS / 二进制体积热点，直到默认门禁真正 `PASS`。
        - 达标后再执行 **1 次**清缓存 Tier 2 三阶段自编译（`stage2 == stage3` + 5 清单逐字节一致 + 3 轮冷 `main.json` 基准），刷新固定 `stage2` 引导器并登记于 `.zig-cache/.cleanup-keep` 第 1 行，勾选 [todos_diagnosis.md](../todos_diagnosis.md) Stage 2B 全部 `[x]`。

## 3. 下一波预告（P0 达标封关后按序推进，每波严控 1–2 条纯粹轨道）

1. **紧随其后的纯清理波（全绿基线恢复波）**：
    - 专项清零当前 7 项历史基线失败套件（`test-store-reclamation` 6 处失败、`test-compiled-packages`、`test-native-value-boundary`、`test-function-analysis`、`test-list-range`、`test-modular-loop`、`test-loop-call-origins`），恢复 100% 全绿基线，再开启 Stage 2C / 4A / 4B。
2. **后续正交功能波候选（全绿基线后，每波 ≤ 2 轨、纯 Tier 1 快验 3–5 分钟、45–60 分钟收口）**：
    - **轨道 A（`S2-C2` 余项）**：`ErrorInternBitset` 精确有限错误集格推导、`bounds/prove.zx` 支配区间 BCE 与去 `ErrorSet!`、独占 `.filter`/同尺寸 `.map`/独占 `.splice` 原地算子。
    - **轨道 B（`S2-C3`）**：`store_interference.zx` $O(1)$ 前缀和、`PlaceKey(symbol, field_idx, kind)` 一层分离字段所有权、单趟 DAG 参数化唯一性摘要 `Summary(f)`。
    - **轨道 C（`S4-A1`）**：两阶段名义类型预注册 + Tarjan SCC 值环检测（放行 `List(T)` 截断的 `JsonValue`/`AstNode`/`Tree`）。
    - **轨道 D（`S4-A2`）**：零拷贝 `array.slice`/`string.slice`、循环内独占字符串拼接融合与 `--warn-loop-copy`。
    - **轨道 E（`S2-C1`）**：三趟线性中端 Place/CFG IR 优化（DAG 内联/SROA、`loop.next` 原地字段写、空块折叠）。

## 4. Swarm 协作与构建测试硬红线（务必遵守）

1. **Swarm 配置**：`CODEX_DELEGATION=off`，分析与实施阶段均可拉起 **2–3 个**（上限 3 个）`neon medium` worker，全员 `workspace="inherit"`（严禁 worktree）；worker **严禁运行 `zig build`**（仅 `zig ast-check`/`zxc fmt --write`/`zxc lint`/`git diff --check`）；全部构建与测试由主控串行经 `python3 scripts/run_bounded.py` 执行并设置 `export ZXC_RESIDENT_GENERATOR=0`。
2. **节奏与硬上限**：单波目标 **45–60 分钟**，硬上限 **120 分钟或 4 次压缩**（严禁超时滞留）；全部 Zig 构建/测试必须带 `-Dgenerated-partitions=4`；常规波用 `python3 scripts/verify_tier1.py`（未改生成 ABI 时下游复用固定 `stage0` 缓存），严禁连续多波跑清缓存 3 阶段全编。
3. **三条性能防退化红线**：（1）禁新增 ≥20 个大可选结构体按值平铺的巨型 facade；（2）大循环内正在写入的数组传入内层 `loop` 必须 `return` 回传，严禁触发 `zx_weaken` 清零 `.cap = 0`；（3）`entries.zig` `.path =` 净变必须 `<= 0`。
4. **当前待清零基线失败清单（仅作参照，严禁新增任何失败，下波即清零）**：
    - `test-store-reclamation`（`owned.zig` 4/13, 12/13, 13/13; `borrowed.zig` 2/4; `failure.zig` 3/4, 4/4）、`test-compiled-packages`、`test-native-value-boundary`、`test-function-analysis`、`test-list-range`、`test-modular-loop`、`test-loop-call-origins`。
