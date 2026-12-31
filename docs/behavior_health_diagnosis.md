# 行为健康诊断

- **最新更新时间**：`2026-12-31 05:03`
- **当前状态**：**健康 / 需跟进 `DX-123`（`03:05` 提示的 `DX-122` 已随 `wave-715` 收口；本周期连落 `wave-714..716` 三笔里程碑，`reserveExclusive` `143 -> 32`、`zx.duplicate` `6 -> 3`、`smoke_stage1` 稳守 `12.06 s / 274 MB / 15.85 MB (+0 B)`；在途 `plan-717` 正跑配套单测，但连续 4 波反复上调 `entry/const.zx` 启发式行数上限且新改 `origins.zx` 平行复制了 `unwrapScopes`，已排入 `DX-123`）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`03:05 -> 05:03`）

1. **三笔里程碑顺利落地，主线稳健、零撞车、零泄漏**：
    - `03:19` 推送 `58b79758a`（`KIT-6L`）：`Arena.rewindRetainingCapacity` 快速路径、`MutBind`/局部 `mut` 独占证明，`reserveExclusive` `143 -> 36`（`-74.8%`），`smoke_stage1` `12.06 s / 274 MB / 15.84 MB`（`emit 7,980 ms`、`15w_norm_low +1.4% PASS`）。
    - `03:53` 推送 `d81477918`（`[x] DX-122` + `KIT-6M`）：统一 `ir_lookup` `MutBind` 解析并拆解 6 个近 `360L` 文件至 `<= 244L`，`reserveExclusive` `36 -> 32`，`smoke_stage1` `12.04 s / 274 MB / 15.85 MB`（`emit 7,971 ms`、`15w_norm_low +1.2% PASS`）。
    - `04:36` 推送 `37a9f883c`（`KIT-6N`）：嵌套 `zx.Arena` `8..32 KiB` 大块复用、`CollectionKind.Pop` 堆来源透传，`zx.duplicate` `6 -> 3`、`suffix_array_lcp 0.079 ms (-64%)`、`persistent_stack_share 0.138 ms (-55%)`、`graph_csr_algos 0.196 ms (-50%)`，`smoke_stage1` `12.06 s / 274 MB / 15.85 MB (+0 B)`（`emit 7,953 ms`、`15w_norm_low +1.4% PASS`）。
    - 在途 `plan-717`（`KIT-6O`）：3 路 `Gemini Helium (XHigh)` 子代理均在 `04:56` 及时清理，修改/新增 `.zx` 全在 `<= 274L`，零 worktree、零残留进程；当前测试任务正运行 `cz1-tests` 与 `ownership-contracts`（约 7 分钟，CPU 正常）。
    - **磁盘缓存提醒**：`packages/test/.zig-cache` 已从 `24G (01:05) -> 26G (03:05) -> 30G (05:03)`（剩余磁盘 `616Gi`），请在测试空闲期顺手清理。
2. **源码级深挖发现（已直接排入 [todos_self_hosted.md](todos_self_hosted.md) `DX-123`）**：
    - **连续 4–5 波反复上调内联魔法数（已有能力的局部缺陷/启发式追赶）**：`git log -p packages/genz/src/analysis/entry/const.zx` 显示 `maximum_loop_leaf_expressions` 从 `112 -> 160 -> 224 -> 288` 连续上调 4 次，`maximum_mut_leaf_expressions` 从 `64 -> 88 -> 160` 上调 3 次，且 `inlined.zx:190` 仍绑死 `Kind.Tuple || (wide && scan.has_switch)`、`inlined.zx:211-218` `thin_wrapper` 仍绕过 `has_call_alloc` 无被调方约束、`inlined.zx:221` 仍阻断纯零分配辅助调用的 `mut` 叶子函数。
    - **`input_aliases/origins.zx` 重复复制刚统一的 `unwrapScopes` 并触发无效双遍扫描**：`analysis/ir/unwrap_scopes.zx:1-36` 已提供 `extra.length` 越界守卫与 `empty_only?: bool`，但在途 `origins.zx:49-72` 又平行手写 `peelEmptyScopes`、`origins.zx:139-153` 保留第三处内联 `Scope` 剥壳，且 `origins.zx:22` 只要 `pass == 0` 任意行命中就会无条件重扫全表（哪怕无后向引用），`pass < 4` 也会静默截断更深反向链。
    - **轻微重复 `sizeClass`**：`arena_runtime/declarations/methods/resize/base_exprs.zx:159-185` 与 `small_tip_exprs.zx:68-78` 重复调用 `sizeClass`（`base_exprs.zx` 现 `285L`）。

## 2. 后续执行与验收提示（供活跃会话参考）

1. **收口 `plan-717` 时正常跑完 11 套件、37 项隔离基准与 `smoke_stage1.py`**，重点盯紧 `emit`（`origins.zx` 双遍扫描与 `unit_meta` 上限从 `192 -> 320`）与 `bin`/`max_rss` 是否相对 `15w_norm_low` 保持稳态；若 `bt17` 调试模式下 `env.debug.disabled` 导致新用例行为偏差，请直接核对编译优化档位而非放宽断言。
2. **收口 `plan-717` 后优先吸收 `DX-123`，不要继续第 5 次微调 `maximum_*_expressions`**：将 `entry/inlined.zx` 改为统一的语义安全性判据（交由 Zig/LLVM 决策内联，补齐 `thin_wrapper` 被调方约束），将 `origins.zx` 剥壳统一复用 `analysis/ir/unwrap_scopes.zx` 并改为仅后向引用触发重扫，空闲期清理 `packages/test/.zig-cache`（`30G`）。
