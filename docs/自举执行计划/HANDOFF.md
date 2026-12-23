# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w573-stage3/bin/zxc-bootstrap` (`14.30 MB`, `14,994,880 B`, `-Dgenerated-partitions=4` 默认；完成 `DX-33` 递归上限统一与零 fail-open、`DX-34` 私有辅助函数切片原地降级与 `borrowed-param-cow-copy` Lint、`render.zig` 精确溢出错误/单次分配)
- **SHA-256**: `0d2dd67137a49b0fb39f84c991f4ac8478bfcd8c63877e9669e5eb7d8e19fd14`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-574.md](waves/wave-574.md)：完成 `ML-1..2`（`match-redundant-subject-compare` + `match-prefer-subject` 规则、28 处存量收敛、`rules/代码规范.md`/`docs/zx_design_doc.md`/`rules/RX开发约定.md`/`SKILL.md` 与漂移测试同步）与 `FM-1..2`（`layout/` 短容器自动折叠 + 泛型/可选/函数头宽/`[{` 紧贴修复、全仓 10,773 文件一遍 100% 幂等净减 116,195 行）；`compiler test` 395/395、`test-shortcut-lint` 19/19、`test-zx-import-order` 105/105、`test-configuration-formatting` 142/142、`doc_examples_drift_test.ts`、`test_repo_rules.py` 33/33、`unref == 0`、`AUDIT=PASS`、`REPO_RULES=PASS`。

## Next Queue

0. **置顶优先（行为健康诊断纠偏）：`DX-36` 隔离剖析并收回 `loop_copy`/`uniqueness` 峰值 RSS（`589–658 MB → ~420–450 MB`）与 `smoke_stage1.py` 耗时（`11.77s → ~11.0–11.4s`）**；同步推进 **`TG-1..5`** 全仓无效测试与检查清理（见 [zx_test_and_gate_hygiene_plan.md](../../zx_test_and_gate_hygiene_plan.md)）与 **`DX-35`**（禁 `import type` 枚举作值）。
1. **纯工具链与语言表达速赢里程碑（`CODEX_DELEGATION=on`）**：
    - `BT-1`：8 条 Blood 借鉴语义/防错 `zxc lint` 规则试点与测试；
    - `EX-1..3`（`const expression` 列表语法 + 3 阶段晋升 `stage0` + 折行二元 Lint）。
2. **语言表达与硬件布局/性能里程碑**：
    - `EX-1..3`（`const expression` 列表语法 + 3 阶段晋升 `stage0` + 折行二元 Lint）；
    - `BT-16`/`BT-17`/`BT-14`/`BT-15` 等 Blood 借鉴硬件布局与 27 项基准专项（每项均经 `skills/blood-as-teacher/scripts/run_bench.py --group BT-XX --assert-target` 过线）。
3. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14` 评估；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
