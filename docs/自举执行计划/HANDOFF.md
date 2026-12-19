# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-522.md](waves/wave-522.md)：对照 [plan-522.md](plans/plan-522.md) 完成 `ST-11a`——在 `zsimd` 落地独立纯 Zig 0.17.1 Vectorscan 移位掩码 SIMD 正则引擎（`zsimd.regex`，含 `Teddy8`/`Truffle` 预过滤、前/逆向密集 DFA、`LimEx64`/`LimEx128` 移位掩码、O(N) Thompson PikeVM 与流式 `RegexSet`），通过全测试、`x86_64` 交叉编译、NEON 汇编核查与隔离对比 `PCRE2-JIT`（9 项命中数 100% 相等，复杂正则快达 **3.33x–9.50x**，ReDoS `0.24 us` 对比超限 `463.66 us`）；`todos_self_hosted.md` 暂保持 `[ ] ST-11` 待 `ST-11b` 接入纯 RX/ZX 后勾选。

## Next Queue

1. **推进 `ST-11b`（将 `zsimd.regex` 接入纯 RX/ZX `std:regex` 并完成隔离对标）**：
    - 按完整子系统在 `packages/std/src/regex/` 落地纯 ZX 移位掩码正则/流式扫描与 RX 编排管线，隔离实测相对同机 `zsimd.regex` `>= 94%` 后勾选 `[x] ST-11`。
2. **推进 `ST-12`**（`genz` 内建 `memcpy`/`memcmp` 尺寸分级向量化降级）。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
