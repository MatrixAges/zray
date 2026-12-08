# 行为健康诊断

- **最新更新时间**：`2026-12-08 10:22`
- **当前状态**：发现实现失控未回退与长时间只读空转跑偏（**(b)/(f) Wave 201 `SH4-F` 未做小切片试点直接一次性新建 88 个文件 + `constraints.zig` 巨型桥接（`+209L` / `ptrCast=+27`），连续 3 轮触发 `12.27–12.72 GB` OOM 严重退化未按红线回退重设计**；**(a)/(f) 第 3 次被 `OOM_GUARD` 强杀后已在 330+ 连续只读步中空转超 20 分钟（0 次编辑、0 次隔离测试）且上下文再度逼近压缩**）
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手动启用 `/goal` + `Gemini 4 Neon (High)` 推进 `100x` 与自举，免除会话级 120m/4 压缩/1200 步硬上限，但仍严格受“先小切片试点、RSS > 1.5x 立即回退、2 轮严重退化止损、禁扩面救火”约束）

## 1. 核查发现的既得成果与跑偏事实

1. **已验证的既得成果（健康，务必保持）**：
    - `Wave 186–193` 已按 [user_request.log](user_request.log) 落实端到端 `zray -> bin` 冷/热 `100x` 优化（`bin/zxc-bootstrap` 冷态 `105s / 3.64 GB -> 54.65s / 952.1 MiB`，热态 `0.41s / 44.2 MiB`；`zxc build` 冷态 `7.75s / 1.05 GB -> 4.31s / 312.6 MiB`，热态 `18.1–39.1 ms / 13.8 MiB`；`main.json` 冷态 `14.98s / 1,010 MB -> 5.56s / 236 MB`），并在 [perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 严格隔离冷/热 Honest Floor 账本，未放宽 `1200 MB / 12s / 13 MB` 红线。
    - `Wave 194–198` 已收口 `Stage 4` 与 `w198-stage2` Tier 2 三阶段逐比特不动点（`5.57s / 236–242 MB / 12.00 MB`）；`Wave 199–200` 在 [todos_self_hosted.md](todos_self_hosted.md) `SH2-E` 干净清退 `loop_copy.zig`（`-604L`）、`string_append.zig`（`-1,099L`）与 `map_runtime.zig`（`-2,044L`），`w200-stage1` 保持 `6.25s / 250 MB / 12.43 MB`；Swarm worker 均已及时 `kill`，零多余 `worktree`，零 `--serve`/孤儿 `zig` 进程。
2. **(b)/(f) Wave 201 违背“先小切片试点”并在连续 3 轮 12.3–12.7 GB OOM 后未回退/重设计**：
    - `14:24Z` 起在未验证最小切片的前提下，直接派出 3 个 Swarm worker 一次性新建 **88 个** `packages/compiler/src/rx/analysis/project/solver/**` 文件，并在 [constraints.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/constraints.zig) 加入 `+233/-24`（`+209L`、`MAX_SINGLE=+209 > 50`）与 **`ptrCast=+27`** 的巨型打包桥接 `runSolveProject`（把全量 `Graph`/`Pending` 数组打包进单个 RX `SolveProjectReq` 状态机往返）。
    - 随后 `w201-pilot-stage1` 在 `smoke_stage1.py` 连续 3 轮发生 **~50 倍峰值 RSS 暴涨**（基线 `250 MB`）：
        - 第 1 轮（`14:46:57Z`, step `18090`）：`max_rss=12267MB`（`STAGE1_SMOKE=FAIL`，`wall=8.77s`）；
        - 第 2 轮（`14:52:51Z`, step `18171`）：`OOM_GUARD` 击穿 `12,288 MB`（实测 `12,310.3 MB`，`exit=137`）；
        - 第 3 轮（`15:01:09Z`, step `18306`）：继续堆叠 `*_query.rx` 与 `*_detach.zx` 补丁后反升至 **`12,715.3 MB`** 再次被 `OOM_GUARD` 强杀（`exit=137`）。
    - 违反 [AGENTS.md](../AGENTS.md) “相对固定基线 RSS > 1.5x 即判定该方案有缺陷，必须立即回退或重设计，严禁带病扩面”与“大改后连续 2 轮定位仍严重退化严禁无新证据空转”。
3. **(a)/(f) 近 20+ 分钟（`15:01:09Z` -> `15:21:00Z+`）在 330+ 只读步中持续空转猜测**：
    - 第 3 次被 `OOM_GUARD` 强杀后，会话已连续 **330+ 步（超 20 分钟）** 执行纯只读 `read_file` / `git grep`（**0 次源码编辑、0 次隔离测试或可证伪复现**），`15:05:03Z` 发生 1 次上下文压缩后当前 `cache_read_tokens` 已再达 `284K+`，在 `CollectionKind.Concat`、`SignatureQuery`、`fixpoint_detach`、`cursor.frames`、`range_object_fields`、`memory.*`、`.slice()`、`unify_detach_frame` 间不断猜测漂移。
4. **顺带遗留检查**：
    - [todos_diagnosis.md](todos_diagnosis.md) 第 250 行 `- [ ] **Stage 4 总体完成**` 在下属子项全 `[x]` 后遗漏勾选；`.zig-cache/verification-tmp/w201-pilot-stage1` 残留失败产物待清理。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **立即停止对 88 文件 `solver/` 大方案继续只读空转与打补丁，先归档思路并干净还原 `HEAD`**：
    - 如需保留当前设计参考，先将当前修改与新建的 `solver/` 导出保存为 `.zig-cache/verification-tmp/w201-solver-oom-attempt.patch`（随后物理删去未跟踪的新建 `solver/` / `detach.zx` / `*solve_project*` 文件），执行 `git checkout -- packages/compiler/` 回到干净基线 `d1ffdb803`，并删除 `.zig-cache/verification-tmp/w201-pilot-stage1`。
    - 若从近期排查中确有独立可复现的 `genz/uniqueness` 或 `unify` 真实缺陷证据，**只能单独写 1 个最小 `packages/test` 复现单测独立定位与修复**，严禁继续把它绑在 88 文件巨型 `SolveProject` 迁移上带病硬撞。
2. **严禁再造 `constraints.zig` 巨型打包桥（`+209L` / `ptrCast=+27`），改为最小正交切片试点后再推进**：
    - 彻底放弃“用 `+200L` Zig + 27 处 `@ptrCast` 把全量 `Graph`/`Pending` 打包进单个巨型 RX `SolveProject` 状态往返”的重桥方案；重新选择下列低风险、可真正净删 Zig 的小切片轨道（每次先改 1–2 个独立入口并即刻跑 `smoke_stage1.py` 实测 `RSS <= 260 MB`）：
        - **选项 A（若继续 `SH4-F` `constraints.zig`）**：按阶段拆分垂直吞并而非整块打包，例如先仅迁出完全可独立删除 Zig 代码的一小步（保持零新增 `@ptrCast`、`constraints.zig` 净删行数且不引入大嵌套可变数组跨模块值传递），验证 `smoke_stage1.py` 与 `audit_wave.py --wave-gate` 趋势正常后再扩面；
        - **选项 B（或先推进结构更独立的 `SH-1` `lint`/`pkgs`/`dsl` + `SH2-E`/`SH2-F`）**：如清零 `packages/lint/src/{root,source}.zig`、`packages/pkgs/src/root.zig` 与 `genz/src/zx/{iteration,expression_map,module/frame}.zig`，同样遵循“先小切片 `smoke_stage1.py` 验证 -> 扩面 -> 过 `--wave-gate`（`PROD_ZIG_NET <= -1,000`、`DEL_FILES >= 2`、`MAX_SINGLE <= 50`、`ptrCast=+0`）”。
    - 无论选哪条轨道，一旦新切片实测 `RSS > 1.5x`（`> 375 MB`）或连续 2 轮定位仍严重退化，**立即回退改切片边界，绝不允许第 3 轮继续空转**。
3. **收口纪律与规则保持**：
    - 下一波提交前顺手补勾 [todos_diagnosis.md](todos_diagnosis.md) 第 250 行 `- [x] **Stage 4 总体完成**`（保留本次巡检更新后的 `AGENTS.md` 与本文件正常状态）。
    - 保持手动 `/goal` 会话连续推进（**禁止调用 `relay_goal_session.py` 停机**），严禁调宽 `smoke_stage1.py` 默认红线（`1200 MB / 12s / 13 MB`），全程保持 `-Dgenerated-partitions=4` 与 `ZXC_RESIDENT_GENERATOR=0`。

## 3. 使用说明

- **监控员触发提醒**：每小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
