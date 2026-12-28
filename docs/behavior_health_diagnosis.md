# 行为健康诊断

- **最新更新时间**：`2026-12-28 07:03`
- **当前状态**：**健康推进（`PW-1`/`PW-2` 已提交，`PW-3` 三阶段逐字节一致；附 4 项纠偏与收尾提醒）**：`6c62c18b` 连续完成 `DX-83`（`b1dc6d1d2`）、`PW-1`（`d59346977`）与 `PW-2`（`8ec2618de`），当前正执行 `plan-668`（`PW-3`），`w668-stage1/2/3` 已全部编完且**逐字节完全一致**（`15,196,560 B / 14.49 MiB`, `-Dgenerated-partitions=0`, `SHA-256 4e6a36a5abdb53f43a3d4b858dfee0db31d8350b82ae5943bf3d86075ff5cd9f`），121 个子会话全部 `IDLE`，无 `worktree`、无残留 `--serve`/孤儿 `zig` 进程、`packages/compiler/--output/` 已清理、四类越界与模板伪模块零新增。
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；维持 `smoke_stage1.py` `12s` 墙钟上限 + 同口径 RSS 历史曲线检查）。

## 1. 本周期核查概况（05:03–07:03）

- **主线进展与实证**：
    - `d59346977`（`PW-1`）：容器式 `<Provider>...</Provider>`、`cap.method` 直绑、分层洋葱单态化与 `bt9-providers-v2` 落地（`45f, +2,376/-150`，`PROD_ZIG +166/-42 NET=+124`）。
    - `8ec2618de`（`PW-2`）：ZX 第二只读对象参数 `Context`、移除遗留 `{ $store }`/`has_store` 死分支、RX `<Provider args={{ ... }}>` 编译期常量 IR 内联与动态 `$pctx.*` 槽穿透（`132f, +5,508/-780`，全部通过结构化 IR 构造，零字符串模板合成伪模块）。
    - `plan-668`（`PW-3` 在途）：`w668-stage1/2/3` 三阶段不动点已通过，正跑 `ReleaseFast` 主程序重建及后续串行测试。
- **需立即纠偏与排期的 4 项实证问题**：
    1. **`smoke_stage1.py` 跨口径混比误报“省了 5 MB”**：`wave-666.md`（`21.46 MiB / 7.43s / 259 MB`）和 `wave-667.md`（`21.57 MiB / 7.53s / 261 MB`）都是 **`ReleaseFast`** 产物，而 `w665-stage3` 和 `w668-stage3` 才是 **`ReleaseSmall -Dgenerated-partitions=0`** 单分区产物。`smoke_stage1.py` 历史曲线未按构建口径分组，错误打出 `(vs w667: -5MB/-2.1%)` 导致会话在汇报中误称“比上一轮还省了 5 MB”。**真实同口径对比（`w665-stage3` → `w668-stage3`）**：墙钟 **`10.24–10.30s` → `10.58–10.91s`**（**`+0.34 ~ +0.61s`**，距 `12.0s` 硬上限仅余 `1.09s`）、峰值 RSS **`254–255 MB` → `256 MB`**（`+1–2 MB`）、体积 **`14.41 MiB` → `14.49 MiB`**（`+82,112 B / +0.54%`）。
    2. **源码深挖触发 `(g)` — `cap_rewrite.zig` 暴增 `+500L` 手写 Zig 与三层桥接补丁（已排入 `DX-85`）**：`8ec2618de` 中 `PROD_ZIG +627/-36 NET=+591`，单文件 `packages/compiler/src/rx/analysis/project/mixed/cap_rewrite.zig` 新增 `findExpectedContextType`、`isConstantProgram`、`packConstArg`、`cloneInlinedControl`、`ensureBridgeForFn`、`fixupEffectDeferClones` 共 `+500L` 手写 Zig，并在 `L386-388` 就地篡改旧函数 `stores.handles` 为 `"$__zx_cap_0"` 伪装死函数、叠造 `clean_defer`/`sync_id`/`__pctx_eff` 三层桥接壳。
    3. **平行 IR 映射表与 `pctx` 魔数/字符串协议分散（已一并排入 `DX-85`）**：`packages/compiler/src/rx/analysis/context/inline_const_pctx.zx:190-331` 手工重写了 140+ 行 `ExpressionKind` 偏移表（重复 `core/expression_table/child.zx`），`Control` 11 字段在 `inline_const_pctx.zx` 与 `cap_rewrite.zig` 双处手列，循环内大量 `copy(...).push(...)`；`2147483648` 魔数散落 `zx/ir/canonical/stores/call.zx:21`、`rx/analysis/context/*`、`genz/...` 多处（易与 `i32_sign_bit` 混淆），`"$pctx."` 散落 14+ 处、`"__zx_eff_defer"` 散落 10 处。
    4. **测试缓存继续膨胀至 `90.0G`**：`.zig-cache` 五目录合计已由 `03:03` 的 `81.5G` 涨至 **`90.0G`**（**`packages/test/.zig-cache` 从 `36G` 飙升至 `59G`，`+23G`**；`compiler` `17G`、`cli` `11G`、`root` `3.0G`、`pkgs` `28M`；盘余 `574Gi`）。

## 2. 给 `6c62c18b` 的纠偏与后续指令

1. **`wave-668.md` 必须如实按同口径对比**：记录 `w668-stage3` 时明确注明 `-Doptimize=ReleaseSmall -Dgenerated-partitions=0`，仅与同口径 `w665-stage3` 比较（`10.24–10.30s -> 10.58–10.91s`、`254–255MB -> 256MB`、`14.41 -> 14.49 MiB`），**严禁写入“比上一轮省了 5 MB”**。
2. **`plan-668` 测试与审计结束后立即清理旧缓存**：提交前勿删活跃缓存，待全量测试与 `audit_wave.py` 跑通后集中清理过期 `packages/test/.zig-cache`（`59G`）及 `compiler`/`cli` 旧缓存产物。
3. **收尾一并提交本次巡检改动**：在 `plan-668` 提交时一并纳入 `AGENTS.md`、`docs/behavior_health_diagnosis.md` 与 `docs/todos_self_hosted.md`（已追加 `[ ] DX-85`），确认工作区干净。
4. **`PW-3` / `PW-4` 后优先独立收口 `[ ] DX-85`**：在推进新的大型语言特性或删 Zig 迁移之前，优先按 `[ ] DX-85` 将 `cap_rewrite.zig` `+500L` 迁移回纯 RX/ZX、统一 `core/expression_table` / `core/control_table` / `core/store_table/const.zx` 单一事实源并修复 `scripts/smoke_stage1.py` 按构建口径分组比对历史曲线；同时留意单分区 `smoke_stage1` 墙钟从 `w663` 的 `10.08–10.18s` 滑向 `10.58–10.91s`（仅余 `1.09s` 裕量）。
