# 行为健康诊断

- **最新更新时间**：`2026-12-30 03:05`
- **当前状态**：**健康推进中（`6c62c18b` 已连续交付 `LG-1` 与 `LG-2` 两个完整里程碑，当前推进 `plan-694` / `LG-3` 排查单条边界测试越界；附磁盘缓存翻倍预警 `55.5 GB` 与 3 项新 `(g)` 待办 `DX-105..107` 已直接排入 `docs/todos_self_hosted.md`）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论与实证变化

1. **【健康推进】自 `01:05` 上轮巡检以来连续完成 2 个完整里程碑（`packages/website/` 零改动）**：
    - `01:32` 提交 `c6e6fdfdb`（`wave-692` / `LG-1`）：落地 `Kind.TypeParam`/`Kind.TypeTemplate`、具名多参/零参默认导出、Barrel `Seq`/`Cursor` 生成器再导出、泛型 `lint`/`format` 检查、`DX-102` 试点（`import_order.zig`）与 `DX-103` 主症豁免；`AUDIT=PASS (EFF_RX_ZX=+2242, SEED_NET=+0)`，`test-lg1=4/4`、`test-state=149/149`、`test-zx-import-order=141/141`、`compiler test=36s`。
    - `02:54` 提交 `3aba55edc`（`wave-693` / `LG-2` + `DX-104`）：落地刚性模板预检、双向合一 `unify`、`.zxcir` 模板持久化、全局去重单态化与后序拓扑裁剪、RX `<Call>` 泛型接入、`checkFiltered` UAF 修复及 `DX-104`；`AUDIT=PASS (EFF_RX_ZX=+3550, PROD_ZIG=+849/-22 NET=+827, SEED_NET=+0)`，`compiler test=50s`、`test-lg2=6/6`、`test-state=149/149`、`format:zray:check=PASS`。
    - 当前正在推进 `plan-694` / `LG-3`：子代理均已通过 `manage_subagents(kill_all)` 正常回收（`07:45Z` 与 `07:58Z`），正定位新边界测试 `188/189` 中唯一一处数组越界（跨 `.zxcir` 去重已一次通过）。
2. **【中度预警 / `(d)`】`.zig-cache` 磁盘占用翻倍至 `55.5 GB`（较 `21:05` 的 `28.2 GB` 增 `+27.3 GB`）**：
    - `packages/compiler/.zig-cache` `29G`（`o/` `19G` + `tmp/` `8.4G`）、`packages/test/.zig-cache` `18G`（`o/` `14G` + `tmp/` `2.4G`）、根 `.zig-cache` `5.9G`、`packages/cli/.zig-cache` `2.6G`。
    - 请在 `LG-3` 三阶段冷自编译与收口完成后按 `skills/build-artifact-cleanup/SKILL.md` 清理 `tmp/`（`10.8G`）与过期 `o/` 产物（切勿在运行中删除）。
3. **【轻度预警 / `(b)`】单分区 `smoke_stage1` 墙钟余量窄**：
    - `LG-1` 与 `LG-2` 未单跑 `smoke_stage1`（按计划留至 `LG-3` 晋升统一测）；上次 `w690` 基线 `11.58–11.65s / 265–266MB` 距 `12.0s` 仅余 `0.35s`。`LG-3` 已加 `kind_type_param` 快扫防退化，晋升时必须严格 3× 空载实测过线，不得放宽阈值或传 `--allow-perf-regression`。
4. **【`(g)` 源码级深挖，已直接更新 `docs/todos_self_hosted.md`】**：
    - **`DX-103`（原地修订）**：`expression_policy.zx:69-78,115-133` 已豁免 6 个内建 Hooks 使 `test-state` `149/149` 全绿，仅余按词法名匹配而未核验导入来源的尾项待语义层收口。
    - **`DX-105`（新增）**：`monomorphize/validate_copy.zx:82,102-157` 在自身 BFS 循环内重复调用 `containsOwnedRef` 造成 `O(V*(V+E))` 重复子图扫描，且重复手写 `is_unary`/`directChildSlice`。
    - **`DX-106`（新增）**：`imported/enter/enter.zx:237-243` 与 `count_params.zx:18-24` 重复扫描 `kind_type_param`，且 `count_params.zx`/`has_type_param.zx` 使用堆上 `u32[]` 线性 `includes` 查重。
    - **`DX-107`（新增）**：`monomorphize.zig:257-421` 新增 `+421` 行纯手写 Facade 深拷贝胶水（`LG-1` + `LG-2` 合计净增 `+1,001` 行生产 Zig 胶水；核心逻辑仍在 `.rx`/`.zx`，未退回手写 Zig），后续收敛为统一 `ir` 克隆辅助或随 `SH-4` 消解。

## 2. 轻量收口提醒

1. 当前 `LG-3` 定位完边界测试越界后直接推进三阶段不动点与 3× 空载 `smoke_stage1.py`；若墙钟吃紧可顺手按 `DX-105` 把 `validate_copy.zx:82` 改为循环内直判 `Kind.NativeReference && (second & 1) != 0`（单遍 `O(V+E)`）。
2. `LG-3` 收口后及时清理 `packages/compiler/.zig-cache/tmp`（`8.4G`）与 `packages/test/.zig-cache/tmp`（`2.4G`）及过期 `o/` 产物，保持工作区与磁盘健康。
