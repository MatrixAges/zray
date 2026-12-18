# Wave 502：`genz` 第一性原理代码生成优化、`std:json` 性能对齐与隔离基准里程碑（`SJ-5` Milestone 1）

**结论**：对照 [plan-502.md](../plans/plan-502.md) 完成 `genz` / `core` 第一性原理分析与代码生成底座强化、`std:json` SIMD 管线全线提速、448 份 `simdjson-data` 一致性接入及 `run_bench.py` 隔离 94% 对齐校验改造；隔离实测 **9/14** 测项已达同机 `zsimdjson` 实测吞吐 ≥ 94%（`value_dom` 117.6%/108.5%、`stringify` 105.1%、`minify` 111.6%/96.9%、`utf8` 106.4%/99.9%/94.3%、`stage1` 95.2%），余下 5 项（86.1%–93.8%）转入下一清洁波次收尾 `SJ-5`。

- **Stage0 / Stage1**: 复用 `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap`（`12.20 MB`）；临时 `w502-stage1` `12.37 MB`，`STAGE1_SMOKE=PASS`（空闲 `wall=11.29s <= 12.00s`，`max_rss=317MB <= 400MB`）。
- **Isolated Benchmark Parity**: 相比 `Wave 501`，Tape `twitter` `1.06 -> 5.02 GB/s (91.8%)`、`canada` `-> 2.07 GB/s (91.5%)`、`gsoc` `2.27 -> 7.44 GB/s (93.8%)`、`value_dom` `1.96/0.73 -> 3.64/1.53 GB/s (117.6%/108.5%)`、`stringify` `-> 3.18 GB/s (105.1%)`、`minify` `4.50/7.17 -> 12.75/31.93 GB/s (96.9%/111.6%)`、`typed_shuffled` `2.65 -> 5.02 GB/s (88.6%)`、`ondemand` `7.42 GB/s (91.6%)`，精确校验和 `n=100 text_b=30610 sum=13694000148677478330`。
- **Verify**: `packages/cli` (`ReleaseSmall`)、`packages/test` 9 套件（含 448 份一致性、`ReleaseSafe`）、`packages/compiler` 单测、`x86_64_v3` 交叉编译 (`5.1 MB`)、ARM64 NEON 反汇编（`tbl`/`umaxv`/`addp`/`cnt`/`rbit`/`clz`）与 `format:zray:check` / `zxc lint` / `test:rules 53/53` / `REPO_RULES=PASS` / `AUDIT=PASS` 全绿。
- **`genz` / `core` / `compiler`**：落实静态边界证明消越界（`bounds/`）、循环分支原地更新与复用、常量数组零堆分配、标量记录内联启发及原生 `load16` 向量加载降级，无 `noinline` 退化或特例性能分叉。
- **`std:json` / `std:bytes`**：Landing Stage1 `slash_word` 寄存器位图与 `hasNoSlash`、SWAR/Eisel-Lemire 数值内联、投机 32B/16B `append_escaped` 转义解码、精简 Tape/OnDemand/Typed 状态机及 `fast.equal` `<16B` 短路径。
- **测试、基准与规范**：新增 `conformance_test.zig`（448 份），改造 `run_bench.py` 隔离构建/测试与顺序计时并按 ≥94% 对齐校验，同步保留全局 ≤6% 性能对齐文档更新。
- **Diff**: 生产 `.rx`/`.zx` `EFF_RX_ZX +4170`（`prod_add=+8937`，`+5986/-1816`），`PROD_ZIG +50`（`fast.zig` `+32`、`simd.zig` `+16`、`body.zig` `+2`），零越界新增、零 worktree 或 `--serve` 残留。
