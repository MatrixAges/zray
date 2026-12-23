# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w573-stage3/bin/zxc-bootstrap` (`14.30 MB`, `14,994,880 B`, `-Dgenerated-partitions=4` 默认；完成 `DX-33` 递归上限统一与零 fail-open、`DX-34` 私有辅助函数切片原地降级与 `borrowed-param-cow-copy` Lint、`render.zig` 精确溢出错误/单次分配)
- **SHA-256**: `0d2dd67137a49b0fb39f84c991f4ac8478bfcd8c63877e9669e5eb7d8e19fd14`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-573.md](waves/wave-573.md)：完成 `DX-33`（`core/const` `max_recursion_depth = 128`、清除全仓 `compiler`/`genz` 静默 fail-open、`empty_walk.zx` 携带引用归一显式栈协归纳记忆化）与 `DX-34`（`genz/inline` 循环内私有容器更新辅助函数受控内联 + SROA 原地降级、`hint[borrowed-param-cow-copy]`、`loop_copy/seen_keys.zx` 去重、`render.zig` `SourceTooLarge` 与单次分配、`transfer` 默认 1 平面按需 5 平面）；冷态三阶段 `stage2 == stage3` 逐字节一致晋升 `w573-stage3`（`14.30 MB`），空闲隔离 3× `smoke_stage1.py` **`11.77s / 11.75s / 11.78s`**（均值 **`11.77s`**，峰值 RSS **`589–658 MB`**），`unref == 0`、`AUDIT=PASS`、`REPO_RULES=PASS`。

## Next Queue

1. **纯工具链与格式化/Lint 速赢里程碑（`plan-574`，零新语法、免 `stage0`、`CODEX_DELEGATION=on`）**：
    - `ML-1..2`：`match-redundant-subject-compare` 与 `match-prefer-subject` 规则、全仓约 30 处存量清理与文档同步；
    - `FM-1..2`：格式化器短容器（0–3 项 90 列内数组/对象/调用）自动折叠修复与全仓存量清理；
    - `BT-1`：8 条 Blood 借鉴语义/防错 `zxc lint` 规则试点与测试。
2. **语言表达与硬件布局/性能里程碑**：
    - `EX-1..3`（`const expression` 列表语法 + 3 阶段晋升 `stage0` + 折行二元 Lint）；
    - `BT-16`/`BT-17`/`BT-14`/`BT-15` 等 Blood 借鉴硬件布局与 27 项基准专项（每项均经 `skills/blood-as-teacher/scripts/run_bench.py --group BT-XX --assert-target` 过线）。
3. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14` 评估；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
