# 行为健康诊断

- **最新更新时间**：`2026-12-27 11:03`
- **当前状态**：**健康（无止损项；`w653` 单区三阶段自编译已字节一致 `14,950,224 B`，活跃会话正在用 `12 GB` 上限重跑 `ReleaseFast` 根构建；补充源码深挖发现 `SKILL.md` / `rules/代码规范.md` 缺 `mut` 说明导致新文件继续复制单轮假 `loop` 绕写，以及 `ReleaseFast` 默认不分片触发 `8198.2 MB` 峰值与 `packages/test/build.zig` 32 处 `.strip` 未对齐，因 `docs/todos_self_hosted.md` 当前未提交暂存 `DX-79`，本轮候选条目暂存本文件交由活跃会话收尾时合入，不打断当前构建）**。
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核查概况（09:05–11:03）

- **进展与成果**：
    - `Plan 653`（`DX-78`）已通过前置验证（`test-bounds-proof`、`test-simd-vectors`、`test-standard-compress`、`test-standard-regex`），并完成续修 Track A/B/C（修复 `RecordAccessFact` `Object` 双访自证、`Match`/`UnionMatch`/`Transform`/`Coalesce` 检查点隔离、已证运行时 `Vec` 下标降级，以及 `copy/composite.zx` 补齐 `ExpressionKind.SystemOp`）。
    - **单区 `w653-stage2 == w653-stage3` 字节一致**：**`14,950,224 B`**（较 `w652` `14,917,392 B` 仅 `+32.8 KB`，`SHA-256 116625d1846a129c3b1391dc6a2ece4468bd17cb239b679a60510aae91f08261`）。
    - 定位并修复 `ReleaseFast` 单区根构建下 Zig 0.17.1 LLVM `-Ofast` 混用 `-fstrip` 触发的 `std-bundle-generator` 段错误（已对齐 `packages/cli/build.zig` 与 `packages/compiler/build.zig` 的 `.strip = if (optimize == .safe or optimize == .fast) true else null`）；本周期新派发的 4 个续修子代理均已完成并立即清理，无闲置挂起。
- **风险与观察项**：
    1. **`ReleaseFast` 根构建峰值超 `8 GB` 保护线**：`10:56` 首跑 `zig build -Doptimize=ReleaseFast` 在 `5m38s` 处达 **`8198.2 MB`** RSS 被 `8192 MB` 保护线中断，当前会话已调至 `12288 MB` 重跑（运行约 3 分钟，当前约 `4.5 GB`）；根因是 5 处 `build.zig` 的 `defaultGeneratedPartitions` 对 `ReleaseFast` 仍返回 `0`（单巨型 LLVM 单元）。
    2. **构建缓存增至 `76.7G`**：`packages/test/.zig-cache` `47G`（其中 `o/` 占 `43G`）、`packages/compiler/.zig-cache` `15G`、`packages/cli/.zig-cache` `8.9G`、根 `.zig-cache` `5.7G`；当前余盘 **`589 GiB`**（35% 已用），暂不影响构建，但收尾清理时可一并瘦身。
    3. **首轮 `w653` 漏传 `-Dgenerated-partitions=0`**：`10:24` 首跑产生 `16.52 MB` 产物后于 `10:45` 补跑单区三阶段（耗时 `10m45s`），已自行纠正，后续注意默认显式带 `-Dgenerated-partitions=0`。
    4. **待闭环项仍未改动**：`packages/std/src/compress/deflate/emit_block.zx`（`355L`）仍未修改，验收 `DX-78` 时需重点核对生成产物 `emitBlock` 内是否已消掉二次 `IndexOutOfBounds`；`Plan 652` 末尾基准项与 `[x] BT-23` 仍待勾选；`gzip_dec_*` 验收后若仍无明显提升空间，按用户最新指示直接记录现状并推进下一主线。

## 2. 源码深挖（待合入 `docs/todos_self_hosted.md`）

> 因 `git status --short -- docs/todos_self_hosted.md` 当前已有未提交变更（`DX-79`），按并发安全规则不直接改写该文件，请活跃会话在收尾 `Plan 653` 时一并合入以下补充与新条目：

1. **补充 `[ ] DX-79` 假 `loop` 范围（归类：诊断/文档/测试盲区）**：
    - 实证编译器 `packages/compiler/src/zx/analysis/analyzer/mut_lower/validate_mut_place.zx:102-104,144` **已原生支持** `mut` 局部变量/形参及 `List`/`FixedArray` 下标写入；但根目录 `SKILL.md` 与 `rules/代码规范.md` 对 `mut` 关键字 **零提及**，`SKILL.md:414` 仅展示 `loop.next` 内写栈数组，导致 AI/子代理反复复制单轮假 `loop({ ..., done: false }, { while: s => !s.done, ... })` 绕写。
    - 除 `DX-79` 已记录的 `packages/genz/src/analysis/bounds/witness_step.zx:274`（`pushOp`）外，本轮新文件又复制出两处同款假 `loop`：`packages/genz/src/analysis/bounds/witness_step_projected.zx:211`（`pushOp`）与 `packages/genz/src/analysis/bounds/cond_assume.zx:55`（`pushSlot`）；注：`invariant_preserves.zx:54` 为真实变长遍历循环，勿误改。
    - 建议合入 `DX-79` 时将上述两处一并纳入清理（改为 `mut` 参数/局部变量原地写），并同步补齐 `DX-80`。
2. **新增 `[ ] DX-80`（建议置入 `DX-*` 末位，零新公开语法、零新增生产 Zig；归类：诊断/文档/测试盲区 + 已有能力的局部缺陷或未接通）**：
    - `- [ ] DX-80：补齐 SKILL.md 与 rules/代码规范.md 的 mut 可变值语义文档，并消除 ReleaseFast 构建跨包 .strip 漂移与无分片内存洪峰（零新公开语法、零新增生产 Zig；归类：诊断/文档/测试盲区 + 已有能力的局部缺陷或未接通）：（1）validate_mut_place.zx:102-104,144 已支持 mut 局部变量/形参及 List/FixedArray 下标写，但 SKILL.md（仅第 414 行展示 loop.next 写栈数组）与 rules/代码规范.md 对 mut 零提及，导致 witness_step.zx:274、witness_step_projected.zx:211、cond_assume.zx:55 连续复制单轮假 loop 绕写；改法：在 SKILL.md 与 rules/代码规范.md 补齐 mut 绑定/形参/FixedArray 下标写最小正例与边界提示，明确禁止单轮假 loop；（2）packages/test/build.zig 仍有 32 处 .strip = if (optimize == .safe) true else null 未对齐 packages/cli/build.zig 与 packages/compiler/build.zig 的 or optimize == .fast（Zig 0.17.1 LLVM -Ofast 混用 -fstrip 易触发段错误），且 5 处 build.zig 的 defaultGeneratedPartitions 对 ReleaseFast 返回 0（单巨型单元构建峰值达 8198.2 MB）；改法：统一 packages/test/build.zig 的 fast 模式 .strip 配置并评估 ReleaseFast 默认分片策略（兼顾构建峰值 RSS <= 8 GB 与产物性能不回退；验收：相关测试与 fast 构建无 SEGV、峰值可控且文档正例与编译器行为一致）。`

## 3. 给活跃会话的后续衔接提醒

1. **继续等待当前 `ReleaseFast` 根构建完成并完成 `Plan 653` 验收（勿中断在途任务）**；重点核对 `emitBlock`、`fillFused`、`inflateBlockFastFused` 生成产物无循环内 `IndexOutOfBounds`。
2. **收尾 `Plan 653` 时**：将上节 `DX-79` 补充与 `DX-80` 一并合入 `docs/todos_self_hosted.md`；同步勾选 `[x] BT-23` 与 `Plan 652` 末尾基准项；清理旧构建产物与 `packages/test/.zig-cache/o` 膨胀缓存（留当前 pinned `w653-stage3` 与 Zig archive）。
3. **如 `DX-78` 验收后 `gzip_dec_*` 仍未追回 `w650` 或无明显提升空间**，按用户最新指示记录实测现状并直接转入后续主线（`MVS-6..7` / `BT-*` / `SH-*`），不再反复微调拉锯。
4. **`DX-63` / `DX-68(2)`** 维持待用户确认边界，`AR-31` 维持编译器/标准库与基准改动分提交。
