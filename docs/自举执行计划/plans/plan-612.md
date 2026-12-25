# Plan 612: `CZ-2` `errReturn` 修复 + 编译期字面量去 `@as`/移位化简 + `CZ-4` `zx_shape` 去重与 `zx.mem` 按需裁剪

- 对应任务：`docs/todos_self_hosted.md` 中的 `CZ-2`（分片函数 `errReturn` 修复 + `request.zx`/`shift.zx` 字面量去 `@as`）、`CZ-4`（`zx_shape_*` 结构去重 + `zx.mem` IR 需求裁剪）及 `--report-unreferenced-bin` 存量 3 项清零。
- 基准守线：Pinned `stage0` = `.zig-cache/verification-tmp/w611-stage3/bin/zxc-bootstrap`（3× 空载 `smoke_stage1.py` `avg = 10.48s` / `265.0 MB` RSS，`main/part_{0..3}/functions.zig` `440,898 L` / `26.97 MB`，`ebN = 11,990`，`@as( = 64,780`）。

## 并发轨道与 `--owns` 分工

### Track 612-A（`CZ-2` `NamespaceType` `errReturn` + `CZ-4` `zx_shape` 去重 + 未引用清零）

- `--owns`：`packages/genz/src/printer/chunks/helper_mode.zx`、`packages/genz/src/printer/expand_chunks.zx`、`packages/genz/src/printer/selection`、`packages/genz/src/analysis/shape`、`packages/genz/src/analysis/uniqueness`
- [x] 在 `packages/genz/src/printer/chunks/helper_mode.zx` 引入 `expressions: Expressions`；当 `span.count == 1` 且顶层声明为 `DeclarationsKind.Constant` 且其 `constant_value` 为 `ExpressionsKind.NamespaceType` 时，向下检查该 `NamespaceType` 内部声明 span（`namespace_type_start..+len`）中的 `zx_abi` / `zx`；同步在 `expand_chunks.zx` 与 `selection/{ranges,indices,slices}.zx` 传入 `expressions: ast[0].expressions`
- [x] 在 `packages/genz/src/analysis/shape/{model.zx,emit/build.rx,walk.zx}` 加入后序规范键去重表（`intern: Map<string, u32>`），使所有无字节串标量统一复用同一 `zx_shape_0` 并对 `Optional` / `List` / `Tuple` / `Object` 递归结构去重（`Kind.Task` 保持原逻辑跳过）
- [x] 清理 `packages/genz/src/analysis/uniqueness/` 下 3 项未引用条目（删除 `order/traverse.rx`、移除 `flow/body/model.zx` 未使用 `Selection` 与 `flow/memo/compatible.zx` 未使用 `Adoption`）

### Track 612-B（降级期同类型整数字面量去 `@as(T, N)` 与常量移位化简）

- `--owns`：`packages/genz/src/analysis/expressions/evaluate/binary`、`packages/genz/src/analysis/operators`
- [x] 在 `packages/genz/src/analysis/expressions/evaluate/binary/request.zx` 读取 `source.emit.log.state.expressions.table` 与 IR 类型 `types`：仅当左右 IR 类型完全相同、为整型标量（`u8..u64`/`i8..i64`）、运算符为对称同宽双目运算（不含 `/` `%` `<<` `>>` 逻辑与向量），且至多一侧为 `@as(T, E.Integer)` 而另一侧不是裸 `E.Integer` 时，安全剥离一侧 `@as`（绝不剥负数字面量、绝不两侧同时剥离）
- [x] 对 `ShiftLeft`/`ShiftRight` 且左侧为定宽整型标量（`u8`/`u16`/`u32`/`i32`/`u64`/`i64`）、右侧为 `@as(..., E.Integer)` 且移位值 `< 位宽` 时，设 `constant_shift: true` 并直解右值；在 `packages/genz/src/analysis/operators/{model.zx,shift.zx}` 跳过 `@truncate`/`@as(u6, ...)`

### Track 612-C（`CZ-4` `zx.mem` 子能力 IR 按需裁剪 + 回归单测）

- `--owns`：`packages/genz/src/analysis/mem_runtime`、`packages/genz/src/analysis/types/definitions/mem.rx`、`packages/genz/src/analysis/types/definitions/mem_origin.zx`、`packages/test/tests/midend/cz1_compact_codegen_test.zig`
- [x] 在 `packages/genz/src/analysis/mem_runtime/program_needs_mem.zx` 输出细粒度 `MemNeeds { copy, eql, order, sort }` 并以结构化 `GrowthScan` 扫描 `growth_scan`（无 `growth_scan` 时保守全开）：`copy` 仅因 `has_growth` / `Sort` / `Reverse` / `Concat` / `Splice` / `AppendSliceAssumeCapacity` 开启；`eql` 仅因 `has_maps` / `Optional` 或 `string`/`u8[]` `==`/`!=` 或相关匹配分支开启；`order` 仅因 `string` `<`/`<=`/`>`/`>=` 或 `has_string && Sort` 开启；`sort` 仅因 `CollectionKind.Sort` 开启
- [x] 在 `packages/genz/src/analysis/mem_runtime/` 拆分 `emit_{fixed_len,copy,eql,order,sort}.rx` 条件门控（仅在 `copy || eql || order` 时在 `prepare.zx` 发射 `use_simd`/`Vec16`），并在 `packages/genz/src/analysis/types/definitions/mem.rx` 接入四项全假早退与 `needs` 传递
- [x] 在 `packages/test/tests/midend/cz1_compact_codegen_test.zig` 追加同类型整数字面量去 `@as`、常量移位化简、`zx_shape_*` 去重、`zx.mem` 四档按需裁剪及 `NamespaceType` `errReturn` 回归用例（不删改/放宽任何既有断言）

## 主控验证与收口清单

- [x] `w612-stage1` 构建并核验 `main/part_{0..3}/functions.zig`（`ebN == 0`、`@as(` `-20.2%`）、`blake3_16mb` / `alloc_churn_mixed` `.abi.zig` 各净减 `-19.4 KB`
- [x] 分批跑通全部 Tier 1 测试（含 `test-state` 与 `test-standard-resources` 单跑）、根构建、`compiler -p0` & `test`、`pkgs`、`cli test` 及 `--report-unreferenced-bin`（0 违例）
- [x] `w612-stage2 -> w612-stage3` 逐字节收敛（`17,565,392 B`, `SHA-256 caab4f0dd5dfabbce6095e490db347ca7a67ab4f3fe577475e12d1246d7373c6`）、3× 严格空载 `smoke_stage1.py`（avg `10.47s` / `268.3 MB`）、清理并固定 `w612-stage3`、`audit_wave.py --wave-gate` 通过并全量提交推送
