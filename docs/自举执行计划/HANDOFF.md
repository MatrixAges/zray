# Goal Session Handover (`HANDOFF.md`)

## 1. 当前定位与最新基线

- **最新基线**：`master`（已清理偏航会话半成品、修齐 `scripts/verify_tier1.py` 全步骤 `-Dgenerated-partitions=4` 与 `ReleaseSmall` 缓存复用，并收紧 `scripts/smoke_stage1.py` 默认硬门禁至 `<= 1200 MB RSS / <= 12s wall / <= 13 MB bin`；本轮止损已将 `packages/` 全部未达标实验改动去探针后归档至 `.zig-cache/verification-tmp/p0-stage2b-archive-20261206.patch` 并干净还原 `packages/`，保留全部规则/脚本修正）。
- **固定可用引导器（`.zig-cache/.cleanup-keep` 已按顺序登记，切勿颠倒或误删）**：
    - **Line 1 — 当前可用 `stage0` 引导器**：`.zig-cache/verification-tmp/wave163-stage2/bin/zxc-bootstrap`（当前唯一存留的 post-Phase-2B-3 可编译 `HEAD` 引导器，体积 `16.0 MB`，**严禁在刷新出达标新 `stage2` 前删除**）
    - **Line 2 — 不可变性能对比固定基线（仅用于基准对照，不可作 `stage0`）**：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（`main.json` `8.01s wall / 22.1s CPU / 0.93 GB maxrss / 9.72 MB bin`）
- **阶段判定**：当前仍处于 **Carbon 诊断整改期（[todos_diagnosis.md](../todos_diagnosis.md) Stage 0/1/2A/3 已 `[x]`，Stage 2B 仅余 P0 内部 `*const` ABI 性能/内存/体积恢复；未全部 `[x]` 前严禁提前启动 [todos_self_hosted.md](../todos_self_hosted.md) 自举删 Zig 任务）**，收口门禁继续使用 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`。

## 2. 上轮已实证根因与归档补丁（下轮直接复用，无需重复探针！）

- **归档参考补丁**：`.zig-cache/verification-tmp/p0-stage2b-archive-20261206.patch`（干净无探针，包含 Track 1 内部 `*const T` 借用传参、Track 2 `TaggedUnion` 支持 + `view/advance.zx` + `changed_union` 对齐、Track 3 `source_graph/zeroes.zx` + `LowerLoop` 压缩 + `modules.zig` 256-job 分块；**严禁整包 `git apply` 一次性全灌，必须按第 3 节逐片摘取并实测**）。
- **精确量化的 4 项已证实根因**：
    1. **`infer` 阶段 `4,402 MB -> 569 MB`**：`packages/compiler/src/rx/analysis/project/source_graph/zeroes.zx` 存在 $O(N^2)$ `cap = 0` 循环；改用纯 `u64[]` 倍增+尾切片后 `infer` RSS 立即压至 `569 MB`。
    2. **`fa_collect` 并非 RSS 炸弹**：`main.json` 上实测 `fa_collect` 仅分配 `39 MB`（`cap = 100 MB`），切勿再浪费时间排查 `facts/collect.rx`。
    3. **RSS 炸弹 #1 — `basis_workflow` 单次调用暴涨 `+933 MB`（`cap = 1,493 MB`，`64K..1M = 518 MB`，`4K..64K = 316 MB`，而 `basis_retain` 仅保留 `1 MB`！）**：
        - 精确根因：`packages/genz/src/analysis/uniqueness/flow/solve/fixpoint_step.rx` 与 `layer_step.rx` 将 `$in`（含 `work.rows.{held,text_held,written}` 三个 `5,142`-元素 `[][]bool` 切片，合计 `246 KB`）**同时**传给 `fixpoint_visit`/`layer_visits` 和 `fixpoint_apply`/`apply_layer`，触发唯一性分析在每次函数访问前注入 `zx_weaken` 将 `rows.{held,text_held,written}.cap = 0`！
        - 导致 `fixpoint_apply.zx` / `apply_layer.zx` 每次更新均 `allocator.dupe([]const bool, ...)` 复制 3 份 `82 KB` 切片（`~3,800 × 246 KB ≈ 933 MB`），永久抬高 `smp_allocator` RSS 高水位 `+1,091 MB`。
    4. **RSS 炸弹 #2 — `abi_defs` 单次调用暴涨 `+460 MB`（`4K..64K = 443 MB`，`count = 91,260`，`type_cap = 567 MB`）**：
        - `TypeDefinitions.build`（`abi_definitions`）内存在约 `18,000 × 25 KB` 的重复拷贝，需单切片排查 `types/definitions/construct.zx`、`types/state/construct/` 与 `types/state/plan.zx`。
    5. **两处 `TaggedUnion` 已验证陷阱与体积说明**：
        - `packages/genz/src/analysis/state/conversion/view/advance.zx:37-50` 原缺 `Operation.TaggedUnion` 分支（导致 `view/walk.zx` 误用 `types.first[owner]` 触发 `emit_entry` `OutOfMemory` 哨兵），且 `bind_operand.zx:55` 需补 `Operation.TaggedUnion`。
        - `packages/genz/src/analysis/types/shared/decide.zx:58-60` 不可比较未初始化的 `TypeScratch` 列（`state_layouts[index] != abi_layouts[index]`），必须与 `types/state/plan.zx` 统一以 `read(queries[index], Property.Represented)` 判定 `changed_union`。
        - **二进制体积生效阶段**：`stage0 = wave163-stage2` 自身为 `16.0 MB` 且不含内部 `*const` 借用，因此 Track 1 的体积收缩（`<= 13.0 MB`）只在 **`stage1` 编译出的 `stage2`** 中生效（验证体积与全套默认红线时须实测 `smoke_stage1.py --bin <stage2>`）。

## 3. 本波唯一任务：单切片实测推进 P0 ABI 性能/内存/体积恢复（严禁再一次性大铺开！）

> [!CAUTION]
> **铁律**：本波只做 P0 止血封关，**严禁夹带任何新功能（Stage 2C/4A/4B）或无关删行任务**；**严禁调宽 `scripts/smoke_stage1.py` 默认红线（`1200 MB / 12s / 13 MB`）或使用 `--allow-perf-regression`**；**严禁一次性修改 50+ 文件再事后救火**——严格按下面 **每次 1 个最小切片 + `smoke_stage1.py` 实测确认净收益** 的节奏推进！

1. **切片 1（最小 RSS 止血 #1 — `infer` + `basis_workflow`）**：
    - 从归档补丁摘取 `packages/compiler/src/rx/analysis/project/source_graph/zeroes.zx`（及 `partition/demand/group.zx`），并修复 `packages/genz/src/analysis/uniqueness/flow/solve/{fixpoint_step,layer_step}.rx` 消除 `rows.{held,text_held,written}.cap = 0` 弱化。
    - 立即增量编 `stage1` 并运行 `smoke_stage1.py` 实测 `max_rss`（预期直接从 `~1.44 GB` 压至 `~700–900 MB`）确认净收益后再进入切片 2。
2. **切片 2（最小 RSS 止血 #2 — `abi_defs` + 后端分块释放）**：
    - 单点定位并消除 `abi_defs` 的 `4K..64K = 443 MB` 重复拷贝，按需摘取 `packages/compiler/src/backends/zig/{library.zig,modules.zig,output.zig}` 256-job 分块与 arena 释放。
    - 立即增量编 `stage1` + `smoke_stage1.py` 实测确认 `max_rss` 与 `wall` 稳定留足安全余量。
3. **切片 3（内部 `*const T` 借用传参 — 体积与 wall-clock 达标）**：
    - 从归档补丁按最小必要集合摘取 Track 1 内部 `*const T` 借用传参（`genz/src/analysis/{access,expressions/read,external,entry/public,functions/body/execute,invocation/execution,module/workflow/execute,construction/reference}` 与对应 `genz/src/zx/`）。
    - 编 `stage1` -> 用 `stage1` 编 **`stage2`** -> 对 `stage2` 跑默认红线 `python3 scripts/smoke_stage1.py --bin <stage2>`：核验 **`wall <= 12.0s`、`max_rss <= 1200 MB`、`bin <= 13.0 MB`（`STAGE1_SMOKE=PASS`）**！
4. **切片 4（仅在切片 3 后仍需进一步压体积/解锁巨型 facade 时逐个推进）**：
    - 每次只转 **1 个** facade 为 `TaggedUnion`（配合已验证的 `view/advance.zx` + `changed_union`），每转 1 个即跑 `smoke_stage1.py` 确认无 RSS/wall 回退。
5. **硬性退出验收（全部达标才允许 Tier 2 与提交）**：
    - `stage2` 通过默认 `smoke_stage1.py`（`STAGE1_SMOKE=PASS`，禁 `--allow-perf-regression`）。
    - 跑 `python3 scripts/verify_tier1.py`（`TIER1_VERIFY=PASS`，零新增失败）。
    - 执行 **1 次**清缓存 Tier 2 三阶段自编译（`stage2 == stage3` + 5 清单逐字节一致 + 3 轮冷 `main.json` 基准对照 `wave146-stage2`），刷新固定 `stage2` 引导器并登记于 `.zig-cache/.cleanup-keep` 第 1 行，勾选 [todos_diagnosis.md](../todos_diagnosis.md) Stage 2B 全部 `[x]`。

## 4. 下一波预告（P0 达标封关后按序推进，每波严控 1–2 条纯粹轨道）

1. **紧随其后的纯清理波（全绿基线恢复波）**：
    - 专项清零当前 7 项历史基线失败套件（`test-store-reclamation` 6 处失败、`test-compiled-packages`、`test-native-value-boundary`、`test-function-analysis`、`test-list-range`、`test-modular-loop`、`test-loop-call-origins`），恢复 100% 全绿基线，再开启 Stage 2C / 4A / 4B。
2. **后续正交功能波候选（全绿基线后，每波 ≤ 2 轨、纯 Tier 1 快验 3–5 分钟、45–60 分钟收口）**：
    - **轨道 A（`S2-C2` 余项）**：`ErrorInternBitset` 精确有限错误集格推导、`bounds/prove.zx` 支配区间 BCE 与去 `ErrorSet!`、独占 `.filter`/同尺寸 `.map`/独占 `.splice` 原地算子。
    - **轨道 B（`S2-C3`）**：`store_interference.zx` $O(1)$ 前缀和、`PlaceKey(symbol, field_idx, kind)` 一层分离字段所有权、单趟 DAG 参数化唯一性摘要 `Summary(f)`。
    - **轨道 C（`S4-A1`）**：两阶段名义类型预注册 + Tarjan SCC 值环检测（放行 `List(T)` 截断的 `JsonValue`/`AstNode`/`Tree`）。
    - **轨道 D（`S4-A2`）**：零拷贝 `array.slice`/`string.slice`、循环内独占字符串拼接融合与 `--warn-loop-copy`。
    - **轨道 E（`S2-C1`）**：三趟线性中端 Place/CFG IR 优化（DAG 内联/SROA、`loop.next` 原地字段写、空块折叠）。

## 5. Swarm 协作与构建测试硬红线（务必遵守）

1. **Swarm 配置**：`CODEX_DELEGATION=off`，分析与实施阶段均可拉起 **2–3 个**（上限 3 个）`neon medium` worker，全员 `workspace="inherit"`（严禁 worktree）；worker **严禁运行 `zig build`**（仅 `zig ast-check`/`zxc fmt --write`/`zxc lint`/`git diff --check`）；全部构建与测试由主控串行经 `python3 scripts/run_bounded.py` 执行并设置 `export ZXC_RESIDENT_GENERATOR=0`；worker 完成即 `swarm(action="kill")`，严禁闲置挂起。
2. **节奏与硬上限**：单波目标 **45–60 分钟**，硬上限 **120 分钟 / 4 次压缩 / 1200 步**（严禁超时滞留）；全部 Zig 构建/测试必须带 `-Dgenerated-partitions=4`；常规波用 `python3 scripts/verify_tier1.py`（未改生成 ABI 时下游复用固定 `stage0` 缓存），严禁连续多波跑清缓存 3 阶段全编。
3. **三条性能防退化红线**：（1）禁新增 ≥20 个大可选结构体按值平铺的巨型 facade；（2）大循环内正在写入的数组传入内层 `loop` 必须 `return` 回传，严禁触发 `zx_weaken` 清零 `.cap = 0`；（3）`entries.zig` `.path =` 净变必须 `<= 0`。
4. **当前待清零基线失败清单（仅作参照，严禁新增任何失败，下波即清零）**：
    - `test-store-reclamation`（`owned.zig` 4/13, 12/13, 13/13; `borrowed.zig` 2/4; `failure.zig` 3/4, 4/4）、`test-compiled-packages`、`test-native-value-boundary`、`test-function-analysis`、`test-list-range`、`test-modular-loop`、`test-loop-call-origins`。
5. **先单点试点与超时止损红线**：涉及 ABI/Facade/内存/性能改造时，**严禁一次性铺开 100+ 文件再事后救火**；每次仅改 **1 个最小代表性切片** 并立即跑 `smoke_stage1.py` 实测 `wall / max_rss / bin` 净收益后再扩面。若单波触及 **120 分钟 / 4 次压缩 / 1200 步** 时默认门禁仍未达标，立即 `swarm(kill)`、清 `[PROBE]`、导存 `.zig-cache/verification-tmp/` 补丁并干净还原未达标源码（严禁带病提交），更新本文件后止损停机。
