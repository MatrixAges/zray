# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升，3× 空闲隔离 `smoke_stage1.py` `wall=11.37–11.39s`、`max_rss=427 MB`)
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-583.md](waves/wave-583.md)：完成 `BT-4`（`ScratchArena`/生成 `Arena`/`State` 三纪元 `ZXC_RT_SCRUB`/`NOCACHE`/`GUARD` 测试调试开关，`growth/declarations` `is_test` 拷贝计数与 `@returnAddress` 坐标钩子，`allocation_testing` `expectZeroHeapAllocs`/`expectZeroCopies` 接入 `std:json`/`csv`/`bytes_scan`/`compress`/`regex` 与 `State` 16,384 次疏散测试，`.fast`/`.small` 0 指令零开销，并完成 `07:06` 健康诊断两处一致性修正）；`packages/{compiler,cli}`、`test-arena`、`test-rt-debug`、6 组试点、`ZXC_RT_SCRUB/NOCACHE=true` & `GUARD=1`、`pnpm run test:rules` (53/53)、`format:check`、`unref == 0`、`AUDIT=PASS PLAN=OK`、`REPO_RULES=PASS`。

## Next Queue

1. **中期安全/替身/属性测试与硬件布局性能里程碑（`BT-5..9` → `BT-10..25`）**：
    - `BT-5`（供应链级包能力防火墙与传递链 `grants`）与 `DX-37`（`audit_wave.py` 豁免说明 + `genz` 调试运行时去重）；
    - `BT-6`（官方确定性内存测试替身套件 `std:test/*` + `<Provider>`）、`BT-7`（纯 ZX `Tape`/SIMD 标量对拍/FSM `Explore`）、`BT-8`（`IoKind`/`std:fs` 原始字节路径/`std:secure_map`）、`BT-9`（`TestTier` 5 级测试纯度缓存与 1-Hop 增量路由）；
    - `BT-10..25`（每项硬件与性能改造均经 `skills/blood-as-teacher/scripts/run_bench.py` 与 `run_subsystems.py --group BT-XX --assert-target` 过线）；
    - `BIR-0..4` 与 `GBIR-0..5`（`BIRv1`、`bir_verify`、早截断缓存与可选 GPU 微型模型闭环）。
2. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
