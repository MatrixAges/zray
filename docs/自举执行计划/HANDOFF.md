# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w578-stage3/bin/zxc-bootstrap` (`14.27 MB`, `14,961,840 B`, `-Dgenerated-partitions=4` 默认；完成 `DX-35` 禁止 `import type` 枚举/标签联合作为值或模式使用，3× 空闲隔离 `smoke_stage1.py` `wall=11.36–11.48s`、`max_rss=425–427 MB`)
- **SHA-256**: `235c8a45067f649f953cd0adf68484184a6477c27f1842f94b593e19e3698a47`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-578.md](waves/wave-578.md)：完成 `DX-35`（编译器前端零分配追踪模块 `import type` 并在枚举/标签联合值、构造器、`match`/`switch` 模式、`.count` 与 `export const` 初值位置报 `.module` 错误，保留 `isCapability` 优先；清理全仓 8 个 `.zx` 与 3 处内联测试并补齐 6 组正反例）；冷态三阶段 `ReleaseSmall` 不动点 `stage1 == stage2 == stage3` 逐字节一致（`14.27 MB`），3× 空闲隔离 `smoke_stage1.py` `11.36–11.48s / 425–427 MB`，`test-dx123`/`test-generators`/`test-state`/`test-semantic-cache`/`compiler`/`cli`/`doc_examples_drift`/`test:rules`/`format:check`/`unref == 0`/`AUDIT=PASS PLAN=OK`/`REPO_RULES=PASS`。

## Next Queue

1. **语言表达与工具链速赢里程碑**：
    - `BT-1..4`（8 条 Blood 借鉴语义/防错 `zxc lint` 规则、自观测 CLI、基准回执、零分配预算开关）；
    - `EX-1..3`（`const expression` 列表语法 + 3 阶段晋升 `stage0` + 折行二元 Lint）。
2. **硬件布局/性能与 BIR 里程碑**：
    - `BT-5..25`（每项硬件与性能改造均经 `skills/blood-as-teacher/scripts/run_bench.py` 与 `run_subsystems.py --group BT-XX --assert-target` 过线）；
    - `BIR-0..4` 与 `GBIR-0..5`（`BIRv1`、`bir_verify`、早截断缓存与可选 GPU 微型模型闭环）。
3. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
