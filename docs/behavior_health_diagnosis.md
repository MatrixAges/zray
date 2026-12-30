# 行为健康诊断

- **最新更新时间**：`2026-12-30 05:05`
- **当前状态**：**健康推进中（`6c62c18b` 两小时内连续交付 `LG-3`、`LG-4`、`KIT-1..4` 共 6 个完整里程碑，当前推进 `plan-700` / `KIT-5`；磁盘缓存已回落 `-19.0 GB` 至 `36.5 GB`；附 `smoke_stage1` 墙钟余量收窄至 `0.14s` 轻度预警，已修订 `DX-105` 并新增 `DX-110`）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论与实证变化

1. **【健康推进】自 `03:05` 上轮巡检以来连续交付 6 个完整里程碑（`packages/website/` 零改动）**：
    - `03:38` `9ab0ffb1d`（`LG-3`）：单分区 `ReleaseSmall` 三阶段逐字节一致（`16,526,320 B`），3× 空载 `smoke_stage1` `11.83–11.86s` / `272–273MB` 通过并晋升 `stage0`。
    - `03:44` `0fe94e83e`（`LG-4`）：仓内极简泛型规范同步、`doc_examples_drift_test` 7/7 全绿，正式收口 `AR-14`。
    - `04:09` `e149615b4`（`KIT-1`）：交付 `packages/kit` 4 类核心泛型试点（51 `.zx`）、四方基准实验室，并修复单态化后调用方与纯 `.zx` 根所有权刷新遗漏。
    - `04:18` `4c1e93375`（`KIT-2`）：新增 11 类域 I/III 结构（99 `.zx`），15/15 项四方基准零校验和偏差。
    - `04:34` `883552ee4`（`KIT-3`）：新增 6 类域 II 有序/区间/矩阵结构（113 `.zx`），21/21 项四方基准零偏差。
    - `04:53` `a746943b5`（`KIT-4`）：新增 10 类域 IV/V 文本/空间结构（94 `.zx`，累计 31 类 / 357 `.zx`），31/31 项四方基准零偏差。
    - 当前 `plan-700`（`KIT-5`）：图论轨已完成并清理，持久化 HAMT/Vec/Stack/History 轨与基准/测试轨正常推进中；子代理严格遵循 `Gemini Helium (XHigh)` 与 `Workspace="inherit"`，已按期回收。
2. **【显著改善】`.zig-cache` 磁盘占用回落 `-19.0 GB`**：
    - 从 `03:05` 的 `55.5 GB` 降至 `36.5 GB`（`packages/compiler/.zig-cache` `20G`、`packages/test/.zig-cache` `12G`、根 `.zig-cache` `4.5G`、`packages/lint/.zig-cache` `11M`）。
3. **【轻度预警 / `(b)`】单分区 `smoke_stage1` 墙钟余量仅余 `0.14s`**：
    - 轨迹：`w685` `11.25–11.33s / 264–265MB` → `w690` `11.58–11.65s / 265–266MB` → `w694` `11.83–11.86s / 272–273MB`（距 `12.0s` 硬红线仅剩 `0.14s`，较 `w685` 上浮 `+0.55s`、`+8MB`）。
    - 下一次涉及 `stage0` 重建前，建议先合入仍未完成的 `DX-106`（消除 `enter.zx`/`count_params.zx` 重复快扫与堆上 `seen`），严禁放宽 `12.0s` 阈值。
4. **【`(g)` 源码级核实与待办更新（已直接写入 `docs/todos_self_hosted.md`）】**：
    - **`DX-105`（原地修订）**：`validate_copy.zx:71-74,111` 已在 `LG-3` 改为单遍 `O(V+E)` 内联判定并复用 `isUnary`；条目已收窄为清理 `validate_copy.zx`、`contains_owned_ref.zx`、`has_type_param.zx` 三处重复子切片/单参判定。
    - **`DX-110`（新增，放宽隐式窄化规则部分标注“待用户确认后启动实现”）**：`packages/kit/src/` 出现 16 处 `.try_u32.or_zero`（`persistent_map`/`persistent_set` 重复 8 份 `chunkAt`，外加 `history`/`heap`），`packages/std/src/bitset/` 15+ 处、`packages/genz/src/analysis/owned_ref/` 4 处；根因是 `integer_mismatch.zx:43-56` 与 `scalar_builtin.zx:117-160` 仅后端 `bounds/` 做区间/位掩码证明（`AR-16`），前端仍迫使开发者对静态不越界值写 `.try_u32.or_zero`（也会把如 `entries.length` 这类真实潜在越界静默吞为 `0`）。
    - **已排除误报**：`packages/kit/src/` 中 `encoding.decodeUtf8(copy(...))` 经核对 `packages/std/src/encoding_std/decode_utf8.zx:7-13` 确为零拷贝视图，循环内复用可变字节缓冲时 `copy` 具有语义与所有权依据。
    - **`KIT-6` 探针关注点**（已有任务覆盖，不重复立项）：`interval_tree_stab` 峰值 RSS `11.09` vs `2.50 MiB` Blood（`4.4x`，源码 `stab_indices.zx:10-41` 每次查询在 Arena 内堆叠临时 `stack`/`out` 切片）、`inverted_index_gallop` `7.06` vs `2.30 MiB`、`matrix_ikj_mul` `2.92x` Blood / `1.43x` Zig、`suffix_array_lcp` `2.44x` / `2.82x`、`vp_tree_metric` `1.97x` / `2.01x`。

## 2. 轻量收口提醒

1. 当前 `KIT-5` 正常推进即可，无需中断；在 `KIT-5` 中如修改 `heap`/`history` 不再新增无范围证明的静默 `.try_u32.or_zero` 兜底（改用 `integers.narrow` 或明确错误处理）。
2. 下次重建并晋升 `stage0` 前，优先消化 `DX-106` 守住 `smoke_stage1 <= 12.0s` 预算。
