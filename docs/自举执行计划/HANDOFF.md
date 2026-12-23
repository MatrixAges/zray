# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w571-stage3/bin/zxc-bootstrap` (`14.22 MB`, `14,912,160 B`, `-Dgenerated-partitions=4` 默认；完成 `DX-28`/`AR-12`/`DX-29`/`DX-31` 与 `DX-30` Phase 1，已自举打包 `std:bytes/scan`)
- **SHA-256**: `d383a4544fe4f0db36103e07a010ebec10eb7cc9864f449241b7f64a5347c5a8`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-571.md](waves/wave-571.md)：完成 `DX-28`/`AR-12` 自举收尾、`DX-29` 跨容器返回别名 soundness（`body.output` bit 3 `aliased_bit = 8` + 容器穿透检测 + 6 处 `Object` `extra[lhs]` 误读修复）、`DX-30` Phase 1（`packages/std/modules.json` `"bootstrap": true` 纳入 `std:bytes/scan` + `delivery/` 精确诊断）与 `DX-31`（`test-generators` `Debug`/`ReleaseSafe` 双模式 29/29 全绿）；冷态三阶段 `stage2 == stage3` 逐字节一致晋升 `w571-stage3`（`14.22 MB`，`-16.8 KB`），空闲隔离 3× `smoke_stage1.py` **`11.80s / 11.93s / 11.89s`**（均值 **`11.87s`**，峰值 RSS **`423–425 MB`**），`unref == 0`、`AUDIT=PASS`、`REPO_RULES=PASS`。

## Next Queue

1. **紧随 `w571-stage3` 晋升的零拷贝纠偏与文档收口波（`plan-572`，`CODEX_DELEGATION=on`，严守 `AR-31`）**：
    - `DX-30` Phase 2：依托 `w571-stage3` 已打包的 `std:bytes/scan`，统一 `line_map.zx` 与 `render.zig` 复用 `buildLineOffsets`（删除双份重复实现）并勾选 `DX-30` `[x]`；
    - `DX-32`：接通 `.cap = 0` COW 自动共享降级替代返回自别名硬拒绝，恢复非原地循环转移复用（同步修复 `999a0997d` 遗留的 `test-function-updates` 9 组失败至 352/352），回退 `read_sync`/`save_symbols`/`apply_scope_setup`/`owned_iter_cache` 等 23 处热路径 `copy(...)` 与双倍 `cloneMap`，将 `depth >= 16` 改为保守标记/去环记忆化、消除 `result_aliases.zx` 嵌套扫描并收回 `smoke_stage1.py` 耗时至 `~11.2–11.3s`；顺手收口 `advisory.zx` `13`/`14` 共享常量；
    - `AR-29` + `AR-7` + `AR-31`：修正 9 处文档滞后、精简用户文档所有权章节并扩展 `DX-5` 文档编译测试。
2. **随后推进剩余编译器架构整改项与全部自举迁移主线直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14` 评估；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
