# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w570-stage3/bin/zxc-bootstrap` (`14.24 MB`, `14,929,008 B`, `-Dgenerated-partitions=4` 默认；完成 `AR-5` + `AR-11` 并落地 `DX-28` 枚举穷举 `match` 与 `AR-12` 私有函数 5 参数 / 非阻断 lint 提示底座)
- **SHA-256**: `35132b815d911c59cf4d9eb2c5176b2a86064fbce58a074788b7e29069cca338`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-570.md](waves/wave-570.md)：完成 `AR-5` + `AR-11` 并落地 `DX-28`/`AR-12` 编译器与 lint 能力——`Kind.Enumeration` 无 `_ =>` 穷举 `match` 校验与无 `else` Zig `switch`、共享行号表缓存与 7 类 `ConflictReason` 精准建议、私有函数 5 参数放宽、`hint[large-input]`/`hint[prefer-loop-throw]` 非阻断 lint 提示及 `packages/std` 13 文件 `loop` 错误码清零；冷态三阶段 `stage1 == stage2 == stage3` 逐字节一致晋升 `w570-stage3`（`14.24 MB`，`-16 KB`），空闲隔离 3× `smoke_stage1.py` **`11.32s / 11.34s / 11.27s`**（均值 **`11.31s`**，峰值 RSS **`432–434 MB`**），`unref == 0`、`AUDIT=PASS`、`REPO_RULES=PASS`。

## Next Queue

1. **紧随 `w570-stage3` 晋升的 P0/P1 收口波（`plan-571`，`CODEX_DELEGATION=on`，严守 `AR-31`）**：
    - `DX-28` + `AR-12` 自举源码收尾并勾选 `[x]`（清理代表性枚举 `match` 不可达 `_ =>` 如 `state_api_name.zx`，清除 `search_cond.zx` 元组凑参数绕写）；
    - `DX-29`（修复 `genz` 复合返回值经容器元素别名化 `State` 切片未清 `.cap` 的 soundness 缺陷）；
    - `DX-30`（`packages/std/modules.json` `"bootstrap": true` 单一事实源纳入 `std:bytes/scan`、修正 `delivery/` 误导诊断并收口 `line_map.zx`/`render.zig` 重复 `buildLineOffsets`）；
    - `DX-31`（修复 `Debug` 模式下跨模块生成器 `type_only` 触发 `validateExtending` 假失败，恢复 `test-generators` `Debug` 29/29）。
2. **随后推进剩余编译器架构整改项与全部自举迁移主线直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-29`+`AR-7`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14` 评估；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
