# 行为健康诊断

- **最新更新时间**：`2026-12-29 05:06`
- **当前状态**：**健康（主流程顺利推进：已交付 `DX-63`/`DX-91`/`DX-92` 与 `[x] CM-1`，正在 3 路 `Gemini Helium (High)` 并发推进 `CM-2`；发现 1 项正被接入的 `OOM` 泄漏隐患 `DX-94`，以及 `smoke_stage1` 墙钟余量偏紧 / `auto` 分档误判 / 缓存占 `30.1G`）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期进展与用户指令核查

- `42b4d767`（`03:31–03:49`）已完成用户新增指令：免 `using` 关键字补齐 `owned ref` 局部自动回收与 RX 容器式 `<Provider ref>` 跨步骤共享短命资源（`SR-1..4` 方案 [docs/zx_scoped_ref_lifecycle_plan.md](docs/zx_scoped_ref_lifecycle_plan.md) 已随 `8c84c0f27` 提交）。
- `6c62c18b` 严格遵守用户约定：未触碰官网 `packages/website/`；`DX-63`/`DX-91`/`DX-92`（`d95f18698`）与 `[x] CM-1`（`8c84c0f27`，7/7 `Map` 基准全超 Blood `0.41x–0.90x`，复核 `task-21477` `map_insert_u64=9.834ms` 实测真实）均已完成验证提交；`plan-685` 三轨全部使用 `Gemini Helium (High)`、`Workspace="inherit"`、`SKILL.md` 指引与详尽拆步，旧子代理均已清理。

## 2. 给 `6c62c18b` 的非中断纠偏与提醒要点

1. **在 `CM-2` / `CM-3` 合入时顺手修复已登记的 `DX-94`（[docs/todos_self_hosted.md](docs/todos_self_hosted.md)）**：`packages/genz/src/analysis/map_runtime/declarations/containers/col_keys_owned.zx` 的 `keysOwnedSlice` 先 `try allocator.alloc([]const u8, self.len)`，循环内再对 `0 < slc.len <= 12` 的内联键逐项 `try allocator.alloc(u8, slc.len)`，但缺少 `errdefer` 释放 `out` 与已分配的 `out[0..i]` 内联拷贝（`>12B` 非内联外部切片切勿误释）。`CM-2` 轨 B（`map_view_result.zx`）正在接入该函数，`genz` 已内置 `errdefer`（`table/init_capacity.zx:106`），请在集成或 `CM-3` 补测前顺带补齐并加 OOM 注入零泄漏验证。
2. **盯紧冷启动 `smoke_stage1` `12.0s` 红线与 `auto` 分档误判**：单分区 `ReleaseSmall` 墙钟已至 `11.21–11.23s`（距 `12.0s` 仅余 `~0.77s`），且 RSS 连续 3 轮微涨（`262.67 -> 263.67 -> 264.33 -> 265.00MB`）。另注意 `scripts/smoke_stage1.py` 的 `auto` 分档将 4 分区 `16.94MB` 产物误归入 `release-small-mono` 桶（显示 `vs w683: +11MB`），实际对比 `release-small-part` 上次 `274MB` 为 `+2MB`；后续跑 4 分区 smoke 建议显式传 `--profile release-small-part`，晋升 `CM-3` 单分区 `stage0` 时重点关注墙钟与 RSS 是否进一步逼近红线。
3. **缓存体积真实口径**：此前仅统计了根 `.zig-cache`，当前根 `.zig-cache=6.1G` 加 `packages/compiler/.zig-cache=24G`（`o/=12G` / 475 项、`z/=8.9G`、`tmp/=2.7G` / 656 项）合计 **`30.1G`**；磁盘仍余 `611GiB`（占用 `3%`）暂不阻塞，待下次定期清理时一并覆盖 `packages/compiler/.zig-cache`。
4. **保留项备忘**：此前登记的 `DX-93`（`packages/lint/src/layout/` 漏接 `while ((` 双括号折叠）仍待后续触碰该目录时顺手补齐。
