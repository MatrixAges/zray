# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升，3× 空闲隔离 `smoke_stage1.py` `wall=11.37–11.39s`、`max_rss=427 MB`)
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-579.md](waves/wave-579.md)：完成 `EX-1` + `EX-2`（编译器前端支持 `const expression` 列表 15 个算术/回绕饱和/位运算/空合并连接原语、`coalesce` 右结合短路折叠、`ExprNode.expression_list` 标记、`zxc format` 竖向排版与 10 项测试）；冷态三阶段 `ReleaseSmall` 不动点 `stage1 == stage2 == stage3` 逐字节一致（`14.28 MB`），3× 空闲隔离 `smoke_stage1.py` `11.37–11.39s / 427 MB`，`packages/{compiler,cli}`、`test-expression-list`、`test-zx-import-order`、`test-shortcut-lint`、`test-dx123`、`doc_examples_drift`、`test:rules`、`format:check`、`unref == 0`、`AUDIT=PASS PLAN=OK`、`REPO_RULES=PASS`。

## Next Queue

1. **语言表达与工具链速赢里程碑**：
    - `EX-3`（`multiline-binary-expression` 与 `expression-list` Lint 规则 + 全仓折行二元清理 + 文档同步，已完成 `EX-2` 晋升解锁）；
    - `BT-1..4`（8 条 Blood 借鉴语义/防错 `zxc lint` 规则、自观测 CLI、基准回执、零分配预算开关）。
2. **硬件布局/性能与 BIR 里程碑**：
    - `BT-5..25`（每项硬件与性能改造均经 `skills/blood-as-teacher/scripts/run_bench.py` 与 `run_subsystems.py --group BT-XX --assert-target` 过线）；
    - `BIR-0..4` 与 `GBIR-0..5`（`BIRv1`、`bir_verify`、早截断缓存与可选 GPU 微型模型闭环）。
3. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
