# 行为健康诊断

- **最新更新时间**：`2026-12-28 19:03`
- **当前状态**：**健康（含轻量提醒：已新增 `DX-90`；留意 `w677` 冒烟距 `12s` 仅余 `~1.05s`、`packages/cli/src/cli/profile/json_escape.zx` 待随 `JU-4` 或 `DX-90` 清理、构建缓存共 `53.6G`）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；维持 `smoke_stage1.py` `12s` 墙钟上限 + 分档位 RSS 历史曲线检查）。

## 1. 本周期核查概况（17:03–19:03）

- **前序问题清零与主线进展**：
    - `0cebd14bf`（`JU-1`）、`f7ae41516`（`JU-3` 编译器优化）与 `a87524c32`（`JU-3` + `BT-14` 基准收口）严格按 `AR-31` 分批落库；此前提醒的 `json_codec/` `>360L` 文件已全部压至 `<=358L`（最长 `leaf/string_escape_unit.zx` `358L`）。
    - `w676-stage3`（`15.23 MiB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=0`）已晋升；空闲隔离下 `BT-14` `7/7`、`json_ndjson_64k`（`0.58x` Blood）与 `json_gharchive_events`（`0.84x` Blood）全部达标且校验和一致。
    - 当前在途 `plan-677`（`JU-4`）3 轨子代理均已清理，正在编译单分区 `ReleaseSmall` `w677-stage1`。
- **触发 `(g)` 深挖与在途提醒**：
    1. **`zxc lint` 样式检查首错短路（已排入 `DX-90`）**：`packages/lint/src/syntax/style/walk.zx:13,85` 返回 `Issue?` 并在首错处中止循环（`state.issue.is_null`），导致 `JU-4` 新增 3 个规则文件（`605L`）耗费 **58 次串行重试**（子代理 `1745696c` 耗时 43 分钟、51 次 `style:` 失败，父会话再修 7 次）。
    2. **`null` 上下文诊断缺修复建议（并入 `DX-90`）**：`packages/compiler/src/zx/analysis/analyzer/expressions/none.zx:27` 报 `"null requires an optional type context"` 触发一次 `w677-stage1` 中断（已修复），待补 `: T?` 或前置守卫提示。
    3. **引导器耗时与体积逼近红线（`DX-89` 待紧跟推进）**：同档位 `ReleaseSmall` 单分区 `smoke_stage1` 由 `w673` `10.42s / 257MB / 14.62 MiB` 升至 `w676` `10.92–10.95s / 261–266MB / 15.23 MiB`（距 `12.0s` 仅余 `1.05s`）；`json_codec/` 仍保持 `146` 文件 / `16,724L`、`30` 个 `<=15L` 文件且零复用 `@runtime_ast/mut`。
    4. **死导出与缓存累积**：`packages/cli/src/cli/profile/json_escape.zx` 及其 `index.zx:2` `quote` 再导出在 `JU-4` 改造后已全仓零引用；本地缓存升至 **`53.6G`**（`compiler` `25G`、`test` `13G`、根 `9.0G`、`cli` `6.6G`，磁盘余 `606 GiB`）。

## 2. 给 `6c62c18b` 的轻量提醒

1. 继续完成当前 `JU-4` 验证与收口；若 `w677-stage1` 冒烟逼近或突破 `12.0s`，先紧跟推进已排期的 `DX-89` 压回 `json_codec/` 膨胀与耗时，切勿调宽阈值或使用 `--allow-perf-regression`。
2. `JU-4` 提交前可顺手确认并移除零引用的 `packages/cli/src/cli/profile/json_escape.zx` 及 `index.zx:2` 的 `quote` 导出（保留仍在使用的 `package/manifest/write/json/quote.zx`）。
3. `JU-4` 收口后可按需清理 `packages/{compiler,test}/.zig-cache` 陈旧构建缓存。
4. `DX-90`（`zxc lint` 多错误收集与 `none.zx` 诊断增强）已直接写入 `docs/todos_self_hosted.md`，后续按序推进即可，无需打断当前 `JU-4`。
