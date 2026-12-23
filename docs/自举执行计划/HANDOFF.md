# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升，3× 空闲隔离 `smoke_stage1.py` `wall=11.37–11.39s`、`max_rss=427 MB`)
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-581.md](waves/wave-581.md)：完成 `BT-1`（8 条语义与性能防踩坑 `zxc lint` 规则接入 `warning[pitfall]`，`packages/std`+`packages/lint` 试点 `PILOT_PITFALLS=0`，`pitfalls_test.ts` 31/31 全绿）与 `BT-3`（`benchmarks/receipts/*.json` Schema v1、`scripts/bench_receipts.py` 隐私扫描/陈旧检测/防漂移渲染与 8/8 单测）；`packages/{compiler,cli}`、`test-semantic-lint`、`pnpm run test:rules` (53/53)、`format:check`、`unref == 0`、`AUDIT=PASS PLAN=OK`、`REPO_RULES=PASS`。

## Next Queue

1. **工具链与验证速赢里程碑收尾（`BT-2`、`BT-4`；零新语法、免 `stage0`）**：
    - `BT-2`（`zxc map [--sig] [--deps] [--json]`、`zxc show [--callers]`、`zxc check|build --self-profile[-json]`、`zxc profile --static [--compare]`）；
    - `BT-4`（测试期分配器三调试开关 `ZXC_RT_SCRUB`/`NOCACHE`/`GUARD` 与 `expectZeroHeapAllocs`/`expectZeroCopies` 预算断言）。
2. **中期安全/替身/属性测试与硬件布局性能里程碑**：
    - `BT-5..9`（包能力防火墙与 `grants`、`std:test/*` 内存替身、纯 ZX `Tape`/模型检测、`IoKind`/`SecureMap`、`TestTier` 缓存）；
    - `BT-10..25`（每项硬件与性能改造均经 `skills/blood-as-teacher/scripts/run_bench.py` 与 `run_subsystems.py --group BT-XX --assert-target` 过线）；
    - `BIR-0..4` 与 `GBIR-0..5`（`BIRv1`、`bir_verify`、早截断缓存与可选 GPU 微型模型闭环）。
3. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
