# Wave 611: `DX-54` 去重 + `DX-48` 单分区死类型剪枝 + `CZ-3`/`CZ-2`/`CZ-5` 紧凑代码生成 + `DX-55`/`DX-56` 收口

**结论**：完成 `DX-54`、`DX-48`、`DX-55`、`DX-56` 与有状态入口 `zx_exec_arena` 悬垂修复，并在 `genz/src/printer` 解除 `StructType` 阻塞、启用有序内联与 `ErrorValue` 去 `@as`；全仓 `DEV_ZIG -234L`、四分区 `functions.zig` `-77,960L`（`-15.0%`）、单分区 `types` **`9.96 -> 2.36 MB`（`-76.3%`）**、`smoke_stage1.py` 峰值 RSS 创 **`265.0 MB`** 新低。

- **结构指标**：`stage2 == stage3` 逐字节一致（`17,532,224 B / 16.72 MB`）；3× 空载 `smoke_stage1.py` **`wall=10.47s / 10.47s / 10.49s`（avg `10.48s` vs `w610` 同机 `10.47s`）、`max_rss=265 / 263 / 267 MB`（avg `265.0 MB` vs `269.3 MB`）、`ast_check=PASS`**；`main/part_{0..3}/functions.zig` **`440,898 L` / `26.97 MB`**（`block_N: 22,531`、临时绑定 `160,321`、`@as( 64,780`），单分区 `types` **`2.36 MB`（`2` 文件）**、`bad_defs=0`。
- **核心改动**：
    - `DX-54` Zig 去重（`-234 L`）：`adapter.zig` 经 `root.zig:bindSimd` 复用 `simd_with_abi.Bind`；抽取 `sys/os_common.zig` 由 `sys/os.zig` 与 `partition_standard.zig` 共享；抽取 `column_transfer_extern.zig` 由 `memory/root.zig` 统一并删除 `partition_memory.zig`。
    - `DX-48` 与 `type_shards` 提速：`root_files.zx` 移除 `in.partitions.is_zero` 早退使单分区复用死类型剪枝，`scope/scan.zx` 与 `lex/next.zx` 提前前缀守卫加速 `write`。
    - `CZ-3`/`CZ-2`/`CZ-5` 与 `DX-55`：`expression_traits.zx`/`children.zx`/`block_plan.zx` 解除 `StructType` 封锁、放行 `.view()` 与纯非陷阱运算并收紧 barrier 同句顺序；`compact_binary.zx` 收紧 `comparison` 去 `@as` 仅限比较运算、对齐 4 层嵌套紧排；`prepare_input.zx` 修复有 `<State>` 入口误用 `zx_exec_arena` 导致的跨请求悬垂 UAF。
    - `DX-56`：补齐 `cz1` 跨位宽/`f32`/链式运算回归，修正 5 项测试陈旧断言，并在 `verify_tier1.py` 分组接入 `test-state` 与 `Batch C/D`。
- **验证与摘要**：`test-state`（120/120）、`test-standard-resources`（HTTP 70/70 + stdio 50/50）、12 项分批 `packages/test`、根构建、`compiler Debug -p0/-p4 & test`、`pkgs`、`cli`、`format:check`、`test:rules`（58/58）及 `audit_wave.py --wave-gate`（`PROD_ZIG +192/-426 NET=-234`, `SEED_NET=+0`）全绿。
