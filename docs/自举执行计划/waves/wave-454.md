# Wave 454: CB-1c 并行化宿主编译与类型擦除 reserveExclusiveRaw

**结论**：完成 `[x] CB-1c`：移除 `zxc_bootstrap_host` 与 `zxc_host` 对生成分区的假性构建依赖使宿主与分区彻底并行编译，并下传剥离与栈帧裁剪选项；同时在 `packages/genz` 以非泛型 `zx.reserveExclusiveRaw` 收敛生成二进制体量（`-133 KB` 至 `12.79 MB`），`N=4` 冷构建降至 `94.98s`（`N=8` 实测 `83.64s / 1,017.4 MiB`），通过三阶段逐字节不动点及全套回归。

- **Smoke**: `bin=12.79 MB`, `wall=10.04s`, `max_rss=334MB`（`w454-stage3`，`13,414,928 B`，`stage2 == stage3` SHA-256 `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`）
- **Boot**: `boot_cold=94.98s / 1,118.8 MiB`（`N=4` 默认 `ReleaseSmall`，较 `CB-1b` `113.15s` 提速 `-18.17s`）；`N=8` 对比实测 `83.64s / 1,017.4 MiB / 13.19 MB`（因 Zig 每对象独立 `OUTLINED_FUNCTION_*` 无法触发 Apple `ld` ICF 合并，默认保持 `CAP=4` 守住 `<= 13.00 MB` 红线）
- **Verify**: `packages/compiler test-rx`、`packages/cli` 构建、`packages/test`（`test-semantic-lint`, `test-standard-cli`, `test-rx-cli`, `test-ergonomics`, `test-loop-string-copy`, `test-bytes-index`，`194` JS 测例 + Zig 单元全过）、`pnpm run test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`

## 核心改动

- **宿主与分区并行解耦（`packages/compiler/{build.zig,build/parser.zig,build/host_metadata.zig}`, `packages/cli/build/binary.zig`, `packages/test/build.zig`）**：移除 `root.addImport("zxc_generated_objects", objects)` 与 `host.step.dependOn(&partition.step)`，将宿主静态库 `libzxc_bootstrap_host.a` 由 `19 MB` 降至 `2.7 MB` 并与 `partition-objects` / `execution-partition-objects` 并发执行；在 `packages/test/build.zig` 局部补挂 `zxc_generated_objects` 维持 92 个测试入口；将 `.strip`/`.unwind_tables`/`.omit_frame_pointer` 透传至 `standard`/`string`/`host-metadata`。
- **类型擦除 `zx.reserveExclusiveRaw`（`packages/genz/src/analysis/growth/**`）**：新增非泛型 `reserveExclusiveRaw`（`rawAlloc`/`rawRemap`/`rawFree` + `std.math.mul`）并由薄 `pub noinline fn reserveExclusive` 转发（消除每类型重复生成），净缩减 `133 KB`（`N=4`）与 `149.5 KB`（`N=8`）；同步否定扩展态 ABI 截断与表驱动转换等高体量微实验。
- **Codex 执行者配置同步（`AGENTS.md`, `skills/codex-executor/**`, `docs/user_request.log`）**：启用 `CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=default` / `CODEX_CONCURRENT=6`，常规 worker 统一切换至 `gpt-6.3-astra` `medium`（`--research` 维持 `xhigh`），停用 Swarm。
- **Diff**: 22 modified (`+514/-192` in `packages/`+`AGENTS.md`+`skills/`) + 1 new (`reserve_exclusive_raw.zx`, `168L`)，零工作区或 `--serve` 残留。
