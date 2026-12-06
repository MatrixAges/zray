# Goal Session Handover (`HANDOFF.md`)

## 1. 当前定位与最新基线

- **最新基线**：`master`（已按 120 分钟停机止损红线移除全部 `[PROBE]` 探针，将**已实证可将 `max_rss` 压至 `1,012 MB`（`< 1,200 MB` 达标）的整套 RSS 优化改动**归档至 `.zig-cache/verification-tmp/p0-rss-verified-20261206.patch` 并通过 `git apply --check`，另将独立试点 `iteration/assignment/collect.zx` 归档至 `.zig-cache/verification-tmp/p0-collect-list-pilot-20261206.patch`，干净还原 `packages/`；保留 `AGENTS.md`、`docs/behavior_health_diagnosis.md`、`docs/user_request.log`、`skills/codex-executor/scripts/relay_goal_session.py`、`skills/swarm-orchestrator/SKILL.md` 及本交接文件）。
- **固定可用引导器（`.zig-cache/.cleanup-keep` 已按顺序登记，切勿颠倒或误删）**：
    - **Line 1 — 当前可用 `stage0` 引导器**：`.zig-cache/verification-tmp/wave163-stage2/bin/zxc-bootstrap`（当前唯一存留的 `HEAD` 可用引导器；实测 `main.json`: `wall=15.56s`, `max_rss=1540MB`, `bin=15.53MB`, `infer 5339ms / emit 9135ms / write 189ms`，**严禁在刷新出达标新 `stage2` 前删除**）
    - **Line 2 — 不可变性能对比固定基线（仅用于基准对照，不可作 `stage0`）**：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（实测 `main.json`: `wall=8.66s`, `max_rss=927MB`, `bin=9.27MB`, `infer 3849ms / emit 3840ms / write 180ms`）
- **阶段判定**：当前仍处于 **Carbon 诊断整改期（[todos_diagnosis.md](../todos_diagnosis.md) Stage 0/1/2A/3 已 `[x]`，Stage 2B 仅余 P0 内部 `*const` ABI 性能/内存/体积恢复；未全部 `[x]` 前严禁提前启动 [todos_self_hosted.md](../todos_self_hosted.md) 自举删 Zig 任务）**，收口门禁继续使用 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`。

## 2. 本轮已实证根因、RSS 清零验证结果与失败模式排查

### 2.1 `max_rss` 已实证压至 `1,012 MB < 1,200 MB`（`.zig-cache/verification-tmp/p0-rss-verified-20261206.patch`）

在未启用 Track 1 `slice3_track1_rest.patch` 时，实测 `p0-stage1` 在 `main.json` 上的分阶段 `maxrss` 已从基线 `>2,400 MB`（未修前 `1,540–2,400 MB`）降至 **`1,012 MB`**（`p0-stage2` `990–992 MB`），关键热点已逐一证伪/清零：

1. **`infer`（`lib.start`）：`620 -> 611 MB`**：`packages/compiler/src/rx/analysis/project/source_graph/zeroes.zx`（及 `backends/zig/partition/demand/group.zx`、`tasks/captures.zx`）。
2. **`basis_workflow`（4,534 fns）：`611 -> 1,164 MB`（`+553 MB`）清零至 `611 -> 611 MB`（`+0 MB`）**：
    - `packages/genz/src/analysis/uniqueness/order/sequence.zx:23-27` 与 `order/alternatives.zx:100,158`：循环状态 `source: in` 捕获了 `in.stack`，导致 `stack.nodes.cap = 0` 在 AST 顺序遍历中引发 $O(B \cdot E)$ 栈切片频繁重分配；改为 `source: in.omit(["stack"])` 后当场清零。
    - `packages/genz/src/analysis/uniqueness/flow/body/visited.zx`：改 `[0]` + `concat` 二次倍增为定长计数 `push(zero)`。
    - `packages/genz/src/analysis/uniqueness/flow/solve/{model.zx,open_batch.zx,layer_visits.rx,layer_step.rx,apply_layer.zx,fixpoint_step.rx,visit_input.zx,fixpoint_body.zx,fixpoint_detach.zx}`：消除 `weakens` 对 `rows.{held,text_held,written}.cap` 的清零。
3. **`names/`（`fa.after_uniqueness -> lib.after_analysis`）：`1,482 -> 1,844 MB`（`+362 MB`）清零至 `+0 MB`**：
    - `packages/genz/src/analysis/names/types.zx:47-54` 将 `digests: current.digests` 传入只读 `fields(...)` 后再 `current.digests.push(key)`，触发 `digests.cap = 0`（对 `10,980` 类型循环拷贝 `[]const []const u8`）；改由 `names/fields.zx` 原路返回 `{ fields, digests }` 后当场清零。
4. **`abi_defs`（10,985 types）：`1,947 -> 2,279 MB`（`+332 MB`）压至 `835 -> 891 MB`（`+56 MB`）**：
    - `packages/genz/src/analysis/types/state/plan.zx`：`branch.changed` 改由内层循环线性返还；
    - `packages/genz/src/analysis/types/state/{tuple.zx,construct/aggregate.zx}`：`aggregate.zx:87` `values: in.view ? optional.views : optional.values` 同时别名 `values` 与 `views` 导致全部 `Tuple`/`Object` `type_arena` 重分配清零 `.cap = 0`，将 `{ values, views, view }` 线性穿线传入 `tuple.zx` 并拆分索引分支后消除；
    - `packages/genz/src/ast/{context,expressions,statements}/**/*.zx`（36 文件）：修复 `!result.valid` 早退路径返回原 `in.table` 导致的 `.tags`/`.offsets` `.cap = 0` 弱化，以及 `text.zx`/`named.zx` 分支别名；
    - `packages/compiler/src/backends/zig/{library.zig,modules.zig,output.zig}`（256-job 释放）与 `backends/zig/output/**`（15 文件空切片字面量与分支别名修复）。
5. **剩余待压内存空间（如需进一步压低 `driver.zig` `611 -> 835 MB` `+224 MB`）**：
    - `uniqueness/order/walk/nodes.zx` 已消除 shared `empty` 导致的 `4 * O(E^2)` `.dupe`；`uniqueness/function/plan/{flags,growth_flags}.zx` 已修复就地赋值；
    - 实测分析确认 `uniqueness/program/bodies.zig`（4,534 个 `Prepared.Facts` 常驻 `worker.lasting`）中 `usage.plan.sites`（13 列 SoA = `53 B/site`）、`plan.first`、`regions` 与 `nodes.{finish,region}` 在 `sites/classify` 后均不再被 `levels/usage.zx`（`slot >= slot_count` 时 `sites/query` 恒为 `true`）或下游消费；另外 `function/levels/{settle,settle_simple}.zx` 的 `carried` 外层按 `E` 长度每更改 1 个槽位即整表 `.dupe`。下一轮仅需时可轻松再减 `100–250 MB`。

### 2.2 为什么 `wall`（`15.56s / 19.75s > 12.00s`）与 `bin`（`15.53–15.89 MB > 13.00 MB`）仍超限（已完成完整对照剖析！）

1. **已证伪方向 — 切勿再复用 `.zig-cache/verification-tmp/slice3_track1_rest.patch`（已回退）**：
    - 实测将 `slice3_track1_rest.patch` 编译进 `stage2` 后：`cmp-p0s1/out` 与 `cmp-p0s2/out` 生成的 `.zig` 源码 100% 逐字节完全一致，但 **`stage2` 自身在 `main.json` 上反而恶化 `emit 9.37s -> 12.25s`（`+2.88s`、`wall=19.79s`）且二进制膨胀 `+0.22 MB`（`15.67 -> 15.89 MB`）**。
    - 根因：该补丁无视 `minimum_words`（对 2-field 小结构体全量改传 `*const T`），在调用端生成 `6,206` 次栈上取址溢出（`(&block_...)`），同时在被调端通过 `[Identifier, Dereference]` 触发 **`11,588` 次全量 `= (in).*` 2–4 KB 结构体拷贝**，形成调用端+被调端双份拷贝税；且禁用 `entry/public/forward.zx` 转发别名。
2. **相对 `wave146-stage2`（`9.27 MB bin / 8.66s wall / 3.84s emit`），`wave163-stage2`（`15.53 MB bin / 15.56s wall / 9.14s emit`）多出的 `__TEXT +5.97 MB`（`__text +4.85 MB`、`__const +1.09 MB`）与 `+25.15 MB` 粗生成 Zig 的 4 大根因**：
    - **主因 1（`+9.70 MB` Zig、`+1.09 MB __const` 零模板、`17,103` `var state_reference_N`）**：
        - `state/borrowing/collect.zx:124-126` 将 `previous == 0 ? 1 : many_constructions` 改为 `if (state.counts[type_id] == 0) state.counts[type_id] = 1`（使得多处构造的结构体不再被排除出 `counts == 1`）；
        - `state/borrowing/select.zx` 移除了 `&& nested`；
        - `state/frozen.zx` 保留了 `pure_built` / `grown` 使 100 字段 ~2.4 KB 的 `Ast`/`Context` 大结构体保持未装箱状态。结果 `callValue` 96–97% 退化为 `*const value_*`，每次构造包装器都分配 `var state_reference_N = undefined`（`1,052 -> 17,103`）、`__const` 增加 `1.09 MB` 零初始化模板，且 `state/ownership/clear` 写入 **`35,510` 条 `.cap = 0` 清零**（`+2.60 MB` Zig）。
    - **主因 2（`+6.76 MB` Zig、`126,102` `.fromSlice` + `134,665` `.view()`）**：
        - `.rx`（`zx_type_*`）与 `.zx`（`value_*`）双结构体树并在每个 `.rx -> .zx` 边界来回字段级搬运（如 `part_1/zxc_module_506d3b68a73eb73d.zig` 单个文件仅 48 步就反复 `.view()` 2,888 次 + `.fromSlice` 2,887 次），同时 `stage2` 未启用 `p0-collect-list-pilot` 前 `iteration/assignment/collect.zx` 还生成了 `88,376` 行 `.ptr`/`.len`/`.cap` 拆解赋值（`+8.07 MB` Zig）。
    - **主因 3（`+1.83 MB __TEXT`）**：`8e1558959` 将 4 个巨型 facade 改为分组 `TaggedUnion` 包装层后，`genz_emit_facade` 膨胀 `+861 KB`（`759 -> 1,621 KB`）、`compiler_facade` `+485 KB`（`1,101 -> 1,586 KB`）、`genz_analysis_facade` `+482 KB`（`800 -> 1,282 KB`），且全仓 `_OUTLINED_FUNCTION_*` 从 `12.2k` 增至 `19.8k+`。
    - **另注**：单点试点 `p0-collect-list-pilot-20261206.patch`（去掉 `iteration/assignment/collect.zx` `Kind.List` 分支）可干净编译 `stage1 -> stage2`，但单独使用时 LLVM `-O Small` 与手动 `.ptr/.len/.cap` 指令接近，仅降 `bin` `~0.13 MB`、`wall` 仍超 `12s`；且需核查 `stage1 -> stage2`（`p0-stage2-test` 中 `emit` 从 `9.34s` 升至 `11.87s`）与 `wave163-stage2` 自编译产物差异来源（`cmp-p0s1` 相对 `wave163` 多出的 `100 KB` 与 `emit` 差异）。

## 3. 下一步单点最小试点执行方案（严禁整包盲灌或再试旧 Track 1 补丁！）

> [!CAUTION]
> **红线**：严禁使用 `--allow-perf-regression` 或调宽 `smoke_stage1.py`（`1200 MB / 12s / 13 MB`）；严禁重新套用 `slice3_track1_rest.patch`；每次改动只做 **1 个最小清晰假设** 并跑 `stage1 -> stage2`（或 `stage1`）实测 `wall / max_rss / bin`。

1. **步骤 1（恢复 `max_rss <= 1200 MB` 基线，1 分钟验证）**：
    - `git apply .zig-cache/verification-tmp/p0-rss-verified-20261206.patch`，用 `wave163-stage2` 编译 `stage1`，验证 `smoke_stage1.py` 上 `max_rss <= 1050 MB`（确认复现本轮 `1012 MB`）。
2. **步骤 2（单点最小试点攻克 `__TEXT` 与 `emit` 体积/墙钟，按序一次试 1 项并测 `stage2`）**：
    - **试点 2A（`state/frozen.zx` `pure_built` 装箱边界核查）**：对照 `cbe305089:packages/genz/src/analysis/state/frozen.zx`（`built || small`，不含 `pure_built`），测试把超大 `pure_built` 非 `small` / 非 `grown` 对象（如 100 字段 `Ast`/`Context`）恢复为指针装箱，直接实测 `stage2` 的 `max_rss`、`bin`（观察是否回落至 `< 13 MB`）、`emit`（观察是否消除 `17,103` `var state_reference_N`、`126k` `.fromSlice` 与 `88k` `.ptr/.len/.cap` 并把 `wall` 压到 `< 12s`）！
    - **试点 2B（仅若 2A 不足时，单切片修 `state/borrowing/{collect,select}.zx`）**：先用 1 项单独测试恢复 `borrowing/collect.zx` 的 `many_constructions`（或同时恢复 `borrowing/select.zx` `nested` 并调优 `minimum_words`），对比 `stage2` `bin` 与 `max_rss` 净变化。
    - **试点 2C（若 `.rx <-> .zx` 或 facade `__TEXT` 仍占 1–2 MB）**：减少 `facade/wrapped TaggedUnion` 重复单态化（或避免 `.rx` 中对大结构体反复 `.fromSlice`/`view()` 转换），每动 1 处测 `stage2`。
    - **试点 2D（若需更多 RSS 安全余量）**：剪裁 `Prepared.Facts` 中 `classify` 后死字段（`usage.plan.{sites,first}`、`regions`、`nodes.{finish,region}`，`levels/usage.zx` `slot >= count` 直接返回 `true`）及修复 `levels/{settle,settle_simple}.zx` `carried` 按 `repetitions.length` 索引。
3. **步骤 3（退出验收 — 全部达标才提交 `packages/`）**：
    - `stage2` 无任何豁免通过 `python3 scripts/smoke_stage1.py --bin <stage2> --timeout 45`（`STAGE1_SMOKE=PASS`）。
    - 通过 `python3 scripts/verify_tier1.py`（`TIER1_VERIFY=PASS`，零新增失败）、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`（`AUDIT=PASS`）与 `check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）。
    - 执行 **1 次**清缓存 Tier 2 三阶段自编译（`stage1 == stage2 == stage3`、5 清单逐字节一致、3 轮冷 `main.json` 基准），刷新固定 `stage2` 引导器并登记 `.zig-cache/.cleanup-keep` 第 1 行，勾选 `docs/todos_diagnosis.md` Stage 2B 全部 `[x]`，清理临时补丁后提交推送并交棒。

## 4. 协作与构建测试硬红线

1. **Swarm 配置**：`CODEX_DELEGATION=off`，使用 **2–3 个** `hydrogen high` worker，`workspace="inherit"`（严禁 worktree）；worker **严禁运行 `zig build` / `zxc build` / `zxc-bootstrap`**；全部构建与测试由主控经 `python3 scripts/run_bounded.py` 串行执行并设 `export ZXC_RESIDENT_GENERATOR=0`；worker 完成即 `swarm(action="kill")`。
2. **节奏与红线**：构建/测试一律带 `-Dgenerated-partitions=4`；目标 **45–60 分钟**，硬上限 **120 分钟 / 4 次压缩 / 1200 步**；触及上限仍未达标时立即清探针、归档补丁并还原未达标源码止损，严禁带病提交。
