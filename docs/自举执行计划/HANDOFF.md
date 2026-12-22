# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w568-stage3/bin/zxc-bootstrap` (`14.21 MB`, `14,895,552 B`, `-Dgenerated-partitions=4` 默认；完成 `DX-26`：`.omit`/`.pick` 零拷贝下推、对象展开融合、递归嵌套 SROA、非原地 1 未改字段 `var z_upd_` 消除与表达式级 `Match`/`UnionMatch`/`Conditional` `containsBorrowed` 精确 `reference_storage` 块级收口)
- **SHA-256**: `da64650ed8c42be7b01ab67d6fbc890b78c2d5fcd2e9c855e112110e5bc8d22a`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-568.md](waves/wave-568.md)：完成 `DX-26`——消除纯可复用 `.omit`/`.pick` 冗余求值顺序并融合内联展开、泛化 `genz` 递归嵌套 SROA 与 `Scope` 解包、消除非原地 `unchanged_count <= 1` 冗余栈 `var z_upd_`，并在表达式级 `Match`/`UnionMatch`/`Conditional` 分支以精确 `containsBorrowed` 落地 `reference_storage` 块级收口；冷态三阶段逐字节不动点晋升 `w568-stage3`（`14.21 MB`，`-82.7 KB`），空闲 3× `smoke_stage1.py` **`11.28s / 11.24s / 11.26s`**（均值 **`11.26s`**，峰值 RSS **`422–427 MB`**），`test-zc-zero-copy`（38/38，`Debug`/`ReleaseSafe`/`ReleaseSmall`）、`Batch A` 8/8、`test-verification`（113/113）、`unref == 0`、`AUDIT=PASS`、`REPO_RULES=PASS` 全绿。

## Next Queue

1. **继续推进剩余编译器 P0/P1 架构整改项（`CODEX_DELEGATION=on`，每批先建 `plan-NNN.md`，严守 `AR-31`）**：
    - `AR-15` + `DX-24`（清除按路径/源码文本/方法名触发的 6 类特判：包身份 + 声明侧 `internal` 可见性、空数组推导并入正常类型不动点、内建静态方法枚举、`std:state` 导出标记、结构化依赖收集与能力名一次规范化，并删 `lint` 重复 `trusted_utf8` 规则）；
    - `AR-1..3`（前端所有权诊断前移、多诊断收集与 3 处 `@compileError` 前移）；
    - 剩余 `AR-*` P1/P2 项（`AR-8` `<= 8 KB` 调试栈帧、`AR-5`、`AR-11`、`AR-12`、`AR-16`、`AR-24`、`AR-28` 等）。
2. **随后继续推进全部剩余自举迁移主线直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `SH-2.2` / `SH-2.3` → `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` + `CB-3`。
