# Plan 611 (`DX-54` BS-1a Zig 去重 + `DX-48` 单分区类型死代码剪枝 + `CZ-3`/`CZ-2`/`CZ-5` 紧凑代码生成)

- **目标**：在 `HEAD = 62ca4ce8f`（`w610-stage3`，3× 空载 `smoke_stage1.py` **`10.41s / 269.3 MB`**，`main/part_{0..3}/functions.zig` `28.82 MB / 518,858 L`，单分区 `main` `types/` `7.51 MB / 48,553 L types.zig`）基础上，完成以下三项高杠杆精简与性能推进：
    1. **`DX-54`**：彻底消除 `BS-1a` 遗留的三处 Zig 重复（`adapter.zig` 经由 `root.zig:bindSimd` 复用 `simd_with_abi.Bind`；抽取 `sys/os_common.zig` 由 `sys/os.zig` 与 `partition_standard.zig` 共享；抽取 `column_transfer_extern.zig` 并通过 `--dep column_transfer_impl` 由 `memory/root.zig` 统一宿主与分区入口，物理删除 `partition_memory.zig`），净删 Zig ~250–300 行；
    2. **`DX-48`**：移除 `packages/compiler/src/backends/zig/output/type_shards/root_files.zx` 的 `in.partitions.is_zero` 提前返回，为 `--partitions 0` 启用 `root_scope` 死类型剪枝（保留 `!has_root` 保护以兼容未命名根的合成测试），将单分区 `main` `types/` 从 `7.51 MB` 压降至 `~2.47 MB`；
    3. **`CZ-3` / `CZ-2` / `CZ-5` 紧凑代码生成**：
        - `CZ-3`：在 `genz/src/printer/simplify/` 识别零参数 `.view()` 纯读调用与纯非陷阱 `Unary`/`Binary` 运算为无障碍 `simple`，消除 `block_N: { const operand_K = x + 16; break :block_N .{ y.view(), operand_K }; }` 等数万处两行临时块与 `const operand_`/`value_` 绑定；
        - `CZ-2`：`elide_as.zx` 对 `ErrorValue` 放行字面量去 `@as`，并在安全可比较算术/位运算上下文（`p == 30/40/60/70` 且排除 `<<`/`>>`/`orelse`）传递 `comparison` 上下文以消去 ~17,000+ 冗余 `@as(u64, N)`；
        - `CZ-5`：在 `compact == true` 模式下压缩标点空格（区分绑定 `=` 与可接 `.*` 的赋值 `=`）及安全对称双目运算符空白（`a+b`），保持 `Readable` 模式零改动。
- **硬红线**：3× 严格空闲 `smoke_stage1.py` 平均墙钟 **`<= 10.41s`**、`max_rss <= 270 MB`；`nm` 分区 `.o` 零新增外部定义（`bad_defs == 0`）；`stage2 == stage3` 逐字节一致。

## Step 1：创建计划文件（Plan-First）

- [x] 创建并维护本计划文件 `docs/自举执行计划/plans/plan-611.md`

## Step 2：并发执行轨道（严格互斥 `--owns`）

- [x] **Track 611-A (`w611-A-dx54-dedup`)**：完成 `DX-54` 三处 `BS-1a` Zig 去重、物理删除 `partition_memory.zig`，并更新 `core/build.zig`、`compiler/build/parser.zig` 与相关测试 build 接线
    - `--owns`: `packages/std/src`, `packages/core/src/memory`, `packages/core/build.zig`, `packages/compiler/build`, `packages/test/build/compaction_lexer.zig`, `packages/test/build/standard_bytes_scan.zig`
- [x] **Track 611-B (`w611-B-dx48-pruning`)**：完成 `DX-48` 单分区 `root_files.zx` 死类型剪枝开关放行（及对应调用参数精简）
    - `--owns`: `packages/compiler/src/backends/zig/output/type_shards`
- [x] **Track 611-C (`w611-C-cz3-cz5-compact`)**：完成 `CZ-3`（`.view()` 无障碍 + 纯非陷阱节点简化）、`CZ-2`（`ErrorValue` 与算术/位运算上下文 `@as` 消去）与 `CZ-5`（`compact` 模式标点与对称零空格二元运算符）
    - `--owns`: `packages/genz/src/printer`
- [x] **Track 611-D (`w611-D-cz3-unlock`)**：在 `packages/genz/src/printer` 解除 `E.StructType`/`ExternStructType`/`UnionType` 伪 `container` 封锁（在 `children.zx` 遍历字段类型与默认值）、在 `block_plan.zx` 以 `eager_stmt`/`eager_order` 折叠同一语句多操作数临时块，并移除 `binary_operands.zx`/`ResolvedExpression` 的 `emit` 开销
    - `--owns`: `packages/genz/src/printer`
- [x] **Track 611-E (`w611-E-scan-fast`)**：优化 `packages/compiler/src/backends/zig/output/type_shards/{scope/scan.zx,lex/next.zx}`，仅在前缀匹配 `abi_ref`/`sig_ref` 或 `@` 时执行前缀探测与 `nextToken(after)`，消除 `write` 阶段 `+143ms` 开销
    - `--owns`: `packages/compiler/src/backends/zig/output/type_shards`
- [x] **Track 611-F1 (`w611-F1-stateful-arena`)**：修复有 `<State>` 入口标量返回错启 `zx_exec_arena` 导致的 `S4a` 92–95 悬垂引用与 SEGV（`prepare_input.zx` 当 `uses_context || hasContextParameter(...)` 时禁用 `reclaim`）
    - `--owns`: `packages/genz/src/analysis/entry/public/arena/prepare_input.zx`
- [x] **Track 611-F2 (`w611-F2-printer-fixes`)**：修复 `DX-55`（`compact_binary.zx` 移出算术/位运算的 `comparison` 去 `@as` 上下文并对齐对称嵌套二元空白）、收紧 `block_plan.zx` barrier 同语句有序非分支条件，并回撤 `compact_token.zx` / `Token.BindAssignment` 标点去空格以恢复既有测试兼容与 `emit` 速度
    - `--owns`: `packages/genz/src/printer`
- [x] **Track 611-F3 (`w611-F3-tests-tier1`)**：补充 `DX-55` 回归测试（`u8 + @as(u32, 1000)` / `u8 + @as(u32, 1)` / `f32` / 连续算术），修复 `DX-56` 五处既有测试关键字/括号/`@as` 漂移（`s4b1_map_set_test.zig`, `literals_patterns_test.zig`, `use_ref_test.zig`, `bt16_runtime_opt_test.zig`, `integer_widening_test.zig`）并在 `scripts/verify_tier1.py` 拆批补齐覆盖
    - `--owns`: `packages/test/tests/midend/cz1_compact_codegen_test.zig`, `packages/test/tests/collections/s4b1_map_set_test.zig`, `packages/test/tests/collections/bt16_runtime_opt_test.zig`, `packages/test/tests/language/literals_patterns_test.zig`, `packages/test/tests/ergonomics/integer_widening_test.zig`, `packages/test/tests/state/use_ref_test.zig`, `scripts/verify_tier1.py`

## Step 3：主控试点编译与性能隔离验收（`w611-stage1`）

- [x] 终止全部已完成子代理并先格式化全部变更文件（`node scripts/format.mjs` 与 `zxc format --write`）
- [x] 仅编 `w611-stage1`（`ReleaseSafe -Dgenerated-partitions=4`）并检查分区 `.o` 零 `bad_defs`
- [x] 实测 `smoke_stage1.py`（`ast_check=PASS`）、统计 `main/part_{0..3}/functions.zig` 体积/行数/`block_N:`/`operand_`/`@as(` 降幅，以及 `--partitions 0` 生成 `types/` 体积降幅
- [x] 定向测试：`packages/compiler` `Debug -p0/-p4`，`packages/test` `test-cz1`、`test-types-sharding`、`test-compaction-lexer`、`test-standard-bytes-scan` 全绿

## Step 4：全量三阶段与收口归档

- [x] `w611-stage2 -> w611-stage3` 逐字节 SHA-256 一致，3× 严格空闲 `smoke_stage1.py` 均值 `10.48s / 265.0 MB`（新低 `-4.3 MB`）
- [x] 全量回归：根构建、`pkgs`、`cli`、`compiler Debug -p0/-p4 & test`、`packages/test` 分组全绿（含 `test-state` 120/120、`test-cz1`、`test-zc-zero-copy`、`test-bt16`、`test-bt17`、`test-map-set`、`test-integer-widening`、`test-literals-patterns`、`test-types-sharding`、`test-compaction-lexer`、`test-standard-bytes-scan`、`test-standard-path`、`test-mut`、`test-standard-resources` HTTP 70/70 + stdio 50/50）、`format:check`、`test:rules`（58/58）、`check_repo_rules.py` 全绿
- [x] 清理产物、更新 `.cleanup-keep`、同步 `wave-611.md` / `HANDOFF.md` / `todos_self_hosted.md`、`audit_wave.py --wave-gate` 返回 `AUDIT=PASS`，全量提交并推送至 `origin/master`
