# Plan 604: 编译器与打印器卫生清欠（`DX-45(1)` + `DX-46` + `DX-47` + `DX-42`）

> **关联任务**：[todos_self_hosted.md](../../todos_self_hosted.md) `DX-42`、`DX-45`、`DX-46`、`DX-47`
> **基线 `stage0`**：`.zig-cache/verification-tmp/w603-stage3/bin/zxc-bootstrap`（`16.67 MB` / `17,482,688 B`, SHA-256 `aac49841bc73c94101c2313f7418c5fd5009764bf250490dc0813236ffa1645b`）

## 并发执行轨道（严格互斥 `--owns`）

- [x] **Track 1 (`w604-t1-dx47-mut-ssot`)**：`DX-47` 收敛 `mut_mask` 位 31 与上限 `31` 单一事实源并修正上限诊断文案
    - `--owns`: `packages/core/src/function_table`, `packages/compiler/src/zx/analysis/analyzer/module/privates`, `packages/compiler/src/zx/modules/source_signature`, `packages/genz/src/analysis/lower_state/mutation`, `packages/genz/src/analysis/uniqueness/order/mut_symbols.zx`, `packages/test/tests/ownership/mut_test.zig`
    - 在 `packages/core/src/function_table/const.zx` 统一导出 `mut_multi_param_bit` (`0x80000000`) 与 `mut_max_params` (`31`)；消除 `compiler` 与 `genz` 三处重复魔数；将 `mut_limit_message` 改为 `"functions with 'mut' parameters support at most 31 parameters"` 并在 `mut_test.zig` 补充 1 `mut` + 31 只读参数负测。
- [x] **Track 2 (`w604-t2-dx46-printer-synthetic`)**：`DX-46` 用结构化 `constant_synthetic` 标记替换打印期前缀猜测并拆分超长打印文件
    - `--owns`: `packages/genz/src/printer`, `packages/genz/src/ast`, `packages/genz/src/analysis/{aggregate,binding,collections,comparison,construction,external,functions/prelude,growth,intrinsics,iteration,lower_state/emit,match,operators,simd,sorting,state,statements,store,transform,value}`, `packages/test/tests/midend/cz1_compact_codegen_test.zig`
    - 在 `printer/model/statements.zx` 与 `ast/rows/statements.d.zx` 增加 `constant_synthetic: u8[]`（`0=user`/`1=temp`/`2=native_result`）并在各 AST 构造处准确标记（收口期补齐 `binding/execute/{model.zx,write_binding.rx}`、`scope/bindings/publish_binding.zx` 与 `object_update/emit/{bind_changes.zx,write.zx}` 的 `constant_temp` 标记）；删除 `scan_function.zx` 的 `synthetic()` 字符串前缀猜测与 `block_plan.zx` 的 `"native_result"` 字符串比较；将 `expand_chunks.zx`（360L）与 `scan_function.zx`（351L）按职责拆分至 `<= 260L`；在 `cz1_compact_codegen_test.zig` 新增同名 `value_x`/`index_0` 等回归单测。
- [x] **Track 3 (`w604-t3-dx45-regular-calls`)**：`DX-45(1)` 结构化常规调用边取代 `regular_calls/scan_one.zx` 文本回扫
    - `--owns`: `packages/genz/src/render.zig`, `packages/genz/src/zx/modules.zig`, `packages/compiler/src/backends/zig`, `packages/compiler/src/backends/facade`
    - 在 `genz/src/render.zig` 的 `PureAstBundle` 增加 `collectRegularCalls` 从 AST 结构化提取 `.Builtin(.Import).call` 边（支持 `"rendered-v2"` 缓存帧序列化与批量源缓存编解码）；改造 `regular_calls/{model,scan}.zx`、`modules.zig` 与 `backends/facade` 消费结构化边列表，物理删除 `scan_one.zx`/`scan_slice.zx`/`scan_column.zx`/`last_quote.zx` 与 `ScanTask` 文本扫描逻辑。
- [x] **Track 4 (`w604-t4-dx42-bounds-fixed-array`)**：`DX-42` 补齐 `SKILL.md` `FixedArray<Struct, N>` 文档并收敛 `bounds/` 展开槽位与重复辅助
    - `--owns`: `SKILL.md`, `packages/genz/src/analysis/bounds`
    - 在 `SKILL.md` §2.9 补充 `FixedArray<Struct, N>` + `loop` 下标原地写示例；将 `witness_ops.zx`、`witness_cond.zx`、`witness_upper.zx`、`witness_step.zx` 手工 `s0..s7`/`b0..b3`/`s0..s3` 展开重构为 `FixedArray`；抽离 `bounds/` 跨文件纯叶子共享辅助（保持 `witness.zx` 不依赖搜索求解器 `prove_engine.zx`）并压降贴线文件行数。

## 主控串行验收清单

- [x] `audit_wave.py --base HEAD --wave-gate --check-serve` 返回 `AUDIT=PASS`（`unref == 0`、全仓 `.zx/.rx <= 360L`、零新增越界）
- [x] `w604-stage1`（`bootstrap-stage test`）与 `w604-stage2`/`w604-stage3`（`bootstrap-stage test`）构建与编译器单测全绿（逐字节 SHA-256 一致）
- [x] `packages/cli`、`packages/pkgs`、`-Dgenerated-partitions=0`（`Debug`）与三批 `packages/test` 核心套件（含 `test-mut`、`test-cz1`、`test-bounds-proof`、`test-midend-opt`、`test-pipeline`、`test-ownership-contracts`、`test-bt17`、`test-zc-zero-copy`、`test-state-runtime`、`test-std-bundle`、`test-dx123`、`test-rt-debug`）全绿
- [x] 2× 严格空闲 `smoke_stage1.py` 达标（`<= 12.0s / 1200MB`、`ast_check=PASS`）
- [x] 文档收口、仓库检查与完整英文 `feat(...)` 提交推送完成
