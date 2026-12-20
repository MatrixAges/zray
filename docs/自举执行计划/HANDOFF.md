# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w540-stage3/bin/zxc-bootstrap` (`12.85 MB`, `13,471,776 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `062892a28029f9ad307b1acbe86233f56ed27ed72fb5fa67568365901d352609`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-540.md](waves/wave-540.md)：完成 `DX-1`（清理 `<Store>`/`Store setter` 过时报错）、`DX-2`（新增 `describe_type.zx` 补强类型/字段/参数个数/裸符号语法/常量/RX 策略报错）与 `DX-3`（CLI 源码行与 `^` 下划线定位），顺手修复 `lint/syntax/style/header.zx:124` 匿名默认导出函数排序漏检并新增 `test-dx123`。晋升三阶段逐字节不动点 `w540-stage3`（`12.85 MB`, 稳态 3/3 隔离冒烟 `11.23–11.54s / 420 MB`）；全量回归、`unref=0`、`REPO_RULES=PASS`、`format.mjs --check`、`AUDIT=PASS`（`--diagnosis-gate`, `PROD_ZIG=+0`）全绿。

## Next Queue

1. **推进 `DX-1` 剩余 37 处 + `DX-4` + `DX-5` + `DX-6`**：清零 `compiler` 剩余 37 处 `"Store"` 诊断文案；修复 `genz` `MissingCapacity`、空数组 `Knowledge.All` 与 `assume_capacity.zx` 判定缺陷；新增官方文档编译防漂移测试；补齐 `Kind.Atomic/AlignedSlice/PageRegion` 穷尽检查并清理死代码/重复实现。
2. **随后推进 `FS-3b`（`--wave-gate`，需累积 `>= 3,000` 生产 `.rx`/`.zx` 新增行与真实模块工作量证明）**：迁出 `packages/std/src/` 系统/I/O/HTTP/密码学模块（`std:{log,random,time,http}` -> `std:{process,os,child_process,fs,crypto/blake3}`），补齐 `std:sys/{io,process,http}` 薄原语。
3. **随后推进 `FS-4` / `SH-Phase 0`–`SH-Phase 6` / `FS-5` / `CB-1/2` / `GW-6` CI 补跑 / `CB-3`（`M1..6` 待用户确认后启动）**。
