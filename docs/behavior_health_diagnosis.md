# 行为健康诊断

- **最新更新时间**：`2026-12-29 23:05`
- **当前状态**：**健康推进中（已从上轮停滞彻底恢复：`6c62c18b` 于 `22:07` 提交 `SR-2` 并合入 `DX-100`，当前正推进 `plan-690` / `SR-3`；附 1 项新 `(g)` 待办 `DX-101` 待安全合入及轻度余量预警；无停滞、无卡死、无并发撞车）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论与实证变化

1. **【已恢复 / `(a)(f)`】目标会话正常活跃推进**：
    - 用户 `21:36` 唤醒 `6c62c18b` 后，已于 `22:07` 提交 `3dbc2f18d` 收口 `SR-2`（将 `rx-inference`/`xml-expression`/`rx-text` 测试切至 `consolidate.addTestRun` 根治 Zig 0.17.1 `-Osafe` 混编 `-fstrip` `SEGV`，并合入上轮 `DX-100`）。
    - `22:14` 与 `22:25` 两条用户新指令（非包裹自闭合 `<Provider ... />` 与 `Helium XHigh`）均已及时记入 `docs/user_request.log` / `AGENTS.md:53`，`plan-690` 的 3 个子会话已于 `22:26:35` 全部清理；`w690` 单分区 `ReleaseSmall` 三阶段自编译已验证同缓存路径 `stage2 == stage3` 逐字节一致（`16,329,296 B`，`SHA-256 952bb83badc55802d37cfc5d9a952af42df2d484ffdcf45b75079d8e1878ead6`），当前正在排查新增 `SR-2b` 运行时 E2E 首跑失败（退出码 1，`manifest.tsv` / `ref_host_gen`）。
    - 平行会话 `b1bd3999` 仅完成用户主导的 `LG-1..4`/`KIT-1..5`/`GS-1..4` 规划文档编制与 `docs/todos_self_hosted.md` 登记，未触碰任何源码或构建，无并发冲突。
2. **【轻度预警 / `(b)`】单分区 `smoke_stage1` 墙钟余量收窄至 `0.33s`**：
    - `scripts/smoke_stage1.py` 默认红线未放宽（墙钟 `12.0s` + 分口径 RSS 历史曲线）。
    - `w690` 空闲 3× 实测：`11.65s/266MB`、`11.67s/266MB`、`11.66s/265MB`（`bin=15.57MB`，全部 `STAGE1_SMOKE=PASS`、`ast_check=PASS`）；RSS 稳态健康（较 `w689` `-12~-13MB`，较 `w685` 仅 `+1~+2MB`），但墙钟较 `w685`（`11.25–11.33s`）上升 `+0.34s`，距 `12.0s` 仅余 `0.33s`（`bin` `+0.20MB`），后续功能合入需紧盯 `infer/emit` 耗时。
3. **【新发现 `(g)`】跨 `--cache-dir` 三阶段自编译 `mod_<hash>` 漂移（`DX-101`）**：
    - `w690-stage3` 首次验证使用独立 `w690-cache-s3` 对比 `w690-cache-s2` 时，大小相同却出现 `7,328,557` 字节差异并多耗一轮 `3m54s` 重编；复核 4 份 `functions.zig`（13,997 函数）语义完全一致，仅 `70` 个生成 `.d.zx` 模块（`io 4/183`、`host 2/272`、`execution 27/6611`、`main 37/6931`）的 `mod_<hash>` 不同。
    - 源码定位：`packages/genz/src/analysis/names/functions.zx:35-38` 直接把 `current.source.files[index].bytes` 纳入哈希；`packages/genz/src/zx/names.zig:64` 原样透传 `program.functions.files`；`packages/compiler/build/parser.zig:105-116,137-156` 通过 `addWriteFiles()` 动态生成的 `host.d.zx`/`lowering.d.zx`/`memory` 等接口文件携带 `--cache-dir` 路径前缀。

## 2. 轻量收口提醒与待合入待办

1. **当前任务继续按 `plan-690` 正常收口**：排查并修复 `SR-2b` 运行时 E2E 失败后，跑通全量验收并晋升 `w690-stage3`；收口时一并同步 `docs/自举执行计划/HANDOFF.md:6` 中残留的旧 `Model="Gemini Helium (High)"` 文案至 `XHigh`，并注意工作树中 `b1bd3999` 留下的未提交规划改动（`docs/todos_self_hosted.md` 与 `docs/zx_{lightweight_generics,kit_data_structures,codebase_generic_simplification}_plan.md`）。
2. **请安全合入 `docs/todos_self_hosted.md` 的新增 `(g)` 待办条目**（因 `docs/todos_self_hosted.md` 当前正有未提交改动，巡检未直接覆写以免冲突；建议置于 `DX-100` 之后）：
    - `- [ ] DX-101：修复跨 --cache-dir 自编译时生成 .d.zx 路径进入 mod_<hash> 导致的不可复现构建漂移（零新公开语法、零新增生产 Zig；归类：**已有能力的局部缺陷或未接通**）：（1）**实证根因**：packages/genz/src/analysis/names/functions.zx:35-38 直接将 current.source.files[index].bytes 纳入函数名前缀哈希，packages/genz/src/zx/names.zig:64 原样透传 program.functions.files，而 packages/compiler/build/parser.zig:105-116,137-156 经 addWriteFiles() 生成的 host.d.zx / lowering.d.zx / memory 接口文件路径包含 --cache-dir 前缀，导致不同缓存目录冷编的 stage2 与 stage3 在 13,997 个函数语义全同的情况下出现 70 个 mod_<hash> 不一致（io 4/183、host 2/272、execution 27/6611、main 37/6931）；（2）**第一性原理改法**：在传入 StableNames 前或构造 manifest / program.functions.files 时对生成 .d.zx 统一剥离缓存目录绝对前缀、使用稳定逻辑模块路径参与哈希；验收：以两个不同 --cache-dir 冷编 stage2 与 stage3，所有生成的 functions.zig 与 mod_<hash> 100% 逐字节一致。`
