# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w569-stage3/bin/zxc-bootstrap` (`14.25 MB`, `14,945,104 B`, `-Dgenerated-partitions=4` 默认；完成 `AR-15` + `DX-24`：包信任级别 + 声明侧 `internal` 可见性、空数组推导并入常规类型推导并物理删除 `infer/` 与 `skip_list`、`ArrayStaticMethod`/`StateApi` 枚举化、能力名一次规范化、`genz` 结构化 AST 依赖收集并移除重复 `trusted_utf8` lint 规则)
- **SHA-256**: `53343cfd27b46ed129c9035c75950a7b80e5890382a6ded05e9fde965354f8bb`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-569.md](waves/wave-569.md)：完成 `AR-15` + `DX-24`——清除编译器按路径/源码文本/方法名触发的 6 类特判并移除重复 `trusted_utf8` lint 规则，物理删除 `traversal/iteration/infer/` 6 文件与 `infer_initial.zx`（全仓净删 `-1,314` 行）；冷态三阶段 `stage1 == stage2 == stage3` 逐字节一致晋升 `w569-stage3`（`14.25 MB`），空闲隔离 3× `smoke_stage1.py` **`11.39s / 11.34s / 11.29s`**（均值 **`11.34s`**，峰值 RSS **`425–428 MB`**），`test-dx123`（14/14）、`test-fs2d`（12/12）、`test-zc-zero-copy`（3 模式）、`Batch A`、`test-verification`（113/113）、`doc_examples_drift`（28/28）、`unref == 0`、`AUDIT=PASS`、`REPO_RULES=PASS` 全绿。

## Next Queue

1. **继续推进剩余编译器 P0/P1 架构整改项（`CODEX_DELEGATION=on`，每批先建 `plan-NNN.md`，严守 `AR-31`）**：
    - `DX-28`（`Kind.Enumeration` 穷举 `match` 无需 `_ =>` 兜底，含正反例与清理代表性不可达 `_ =>`）；
    - `DX-29`（修复 `genz` 复合返回值经容器元素别名化 `State` 切片未清 `.cap` 的 soundness 缺陷）；
    - `AR-1..3`（前端所有权诊断前移、多诊断收集与 3 处 `@compileError` 前移）；
    - 剩余 `AR-*` P1/P2 项（`AR-5`、`AR-8`、`AR-11`、`AR-12`、`AR-16`、`AR-24`、`AR-28`、`AR-29` 等）。
2. **随后继续推进全部剩余自举迁移主线直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `SH-2.2` / `SH-2.3` → `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-2..6` + `CB-3`。
