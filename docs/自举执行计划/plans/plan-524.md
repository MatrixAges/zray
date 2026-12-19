# ST-12 Plan (`plan-524.md`): `genz` 内建 `memcpy`/`memcmp` 分级向量化降级

## 目标

按照 [todos_self_hosted.md](../../todos_self_hosted.md)（`ST-12`）与 [ENGINEERING METHOD / WAY.md](../../../WAY.md)，分两阶段完成 `genz` 内建 `memcpy`/`memcmp` 尺寸分级向量化降级（`0B`、`1B`、`2..3B`、`4..7B`、`8..16B`、`17..32B`、`33..64B`、`65B..256KiB` 64B 四路循环、`>= 256KiB` 非临时流式存储 `stnp`/`movntdq`）：先在 `zsimd` 完成独立纯 Zig 0.17.1 试点、多目标交叉编译、反汇编检查与空闲隔离基准实测，再基于实测阈值将结构化 AST 降级接回 `packages/genz` 并完成端到端验收。

## Phase 1（`ST-12a`）：独立纯 Zig 试点与分级阈值实测

- [x] **Track M1（`zsimd.mem` 核心实现与构建接入）**：
    - Owns: `skills/simd-toolchain-benchmark/zsimd/src/mem.zig`、`skills/simd-toolchain-benchmark/zsimd/src/root.zig`、`skills/simd-toolchain-benchmark/zsimd/build.zig`
    - 实现 `Mem(force_scalar)` 分级复制（`copyBytes` / `copyBytesFixed` / `copyBytesSimd64` / `copyBytesNonTemporal` / `copyBytesLarge` / `copySlice`）、分级判等（`eqlBytes` / `eqlBytesFixed` / `eqlBytesLarge`）与分级字典序比较（`orderBytes` / `orderBytesLarge` / `lessThanBytes`）。
- [x] **Track M2（全量单测与 `--only-mem` 隔离基准）**：
    - Owns: `skills/simd-toolchain-benchmark/zsimd/tests/mem_test.zig`、`skills/simd-toolchain-benchmark/zsimd/bench/mem_bench.zig`、`skills/simd-toolchain-benchmark/zsimd/bench/main.zig`
    - 覆盖 `0..520` 逐长度及多对齐偏移哨兵校验、随机失配位置、`256 KiB..1 MiB` 非临时流式复制、`Mem(false)`/`Mem(true)` 与 Zig 标准库一致性及 `8B..4MiB` 吞吐对标。
- [x] **`ST-12a` 串行验证与交回**：
    - `Debug`/`ReleaseSafe`/`ReleaseFast` 三档单测全绿、`x86_64-linux-gnu`（`baseline` 与 `x86_64_v3`）交叉编译通过、ARM64 反汇编核验 `stnp`/`dmb ishst`/`eor.16b`/`rev` 零标量退化、15s 冷却后隔离实测 `zsimd_bench --only-mem`（`MEM_BENCH_CHECKSUM_PASS=true`：copy `4KB=141.3 GB/s`, `256KB stnp=135.7 vs @memcpy 140.9`, `1MB @memcpy=138.4 vs stnp 83.2`, `4MB=119.3`；eql `4KB=94.3 (1.37x)`, `64KB=97.6 (1.30x)`；lessThan `4KB=90.8 (24.22x)`, `64KB=95.9 (26.45x)`）并清理 `skills/` 临时构建产物。

## Phase 2（`ST-12b`）：`packages/genz` 结构化 AST 降级接入与终端验收

- [x] **Track G1（`packages/genz/src/analysis/mem_runtime/**`、`types/definitions/{mem.rx,mem_origin.zx,bundle_model.zx,build.rx}`、`zx/types.zig`）**：
    - 落地 43 个纯 ZX/RX 结构化 AST `zx.mem` 模块（零模板、`zero RawCode`），包含平衡分支树的 `copyBytes`（`inline fn`）/`copyBytesFixed`/`copyBytesLarge`（`<= 64 KiB` 64B 四路 SIMD 循环，`> 64 KiB` 交由 `@memcpy` 触发硬件流式）/`copy`、`eqlBytes`/`eqlBytesFixed`（无分支 XOR-OR）/`eqlBytesLarge`/`eql`、`lessThanBytes`/`lessThanBytesLarge`/`cmpBlock16`/`lessThanBytes16`（`use_simd` 门控在 `.stage2_llvm && .little`），并通过 `types/definitions` 接入 `zx.mem`（`program_needs_mem` 按需生成）。
- [x] **Track G2（调用点接入与共享标志透传）**：
    - 接入 `comparison/equality/compare.zx`（`zx.mem.eql`）、`comparison/ordering/compare.zx`（`zx.mem.lessThanBytes`）、`map_runtime/declarations/eql/any_parts.zx`（`mem.eqlBytes`）、`string_append/emit_copy.zx`（`zx.mem.copy`）、`growth/declarations/{allocate,reserve_buffer}.zx`（`mem.copy`/`mem.copyBytes`）与 `ast/body/copy.zx`（除 `assume_capacity.zx` 向量存储断言保留 `@memcpy` 外接入 `zx.mem.copy`），并补齐 `Binary.Input.shared` 必填校验与 `scope`/`match`/`statements`/`fmv` 全路径 `shared` 透传。
- [x] **Track G3（`packages/test` 分级代码生成、正确性、OOM 与隔离基准套件）**：
    - 新增 `packages/test/build/genz_mem_lowering.zig`、`packages/test/tests/midend/mem_lowering/**`，注册 `test-genz-mem-lowering` 与 `bench-st12-mem`，校验生成代码、0..520/4KB/64KB/256KB/1MB/定长/排序/拼接/Map/OOM 正确性及相对同机 `zsimd.mem` `>= 94%` 隔离对标。
- [x] **`ST-12b` 串行验证与提交收尾**：
    - 43 个 `mem_runtime` `.zx`/`.rx` 文件 `zxc lint` 零报错、零越界；`packages/compiler`（`stage1`）与 `packages/cli` 重建通过；`test-genz-mem-lowering`、`test-midend-opt`、`test-writable-buffers`、`test-writable-buffers-no-llvm`、`test-standard-bytes-scan` 与 `test-standard-regex` 100% 通过；隔离 `smoke_stage1.py` 通过（`wall=11.96s max_rss=415MB bin=12.67MB`）；隔离 `bench-st12-mem` 全 23 项对比通过（`ALL_PARITY_PASS=true`, `MIN_PARITY_RATIO=0.9468`，13 项反超或持平，`copy 1MB=135.8 GB/s 1.4587x`、`lt 32B=1.31..2.63x`）；`x86_64-linux-gnu`（`baseline` 与 `x86_64_v3`）交叉编译通过；已勾选 `[x] ST-12` 并准备提交推送。
