# Wave 604: `DX-47` / `DX-46` / `DX-45(1)` / `DX-42` 编译器与打印器卫生清欠

**结论**：完成 `DX-47`（`mut_mask` 位 31 与 `31` 参数上限单一事实源及诊断文案修正）、`DX-46`（结构化 `constant_synthetic` 标记取代打印期前缀猜测并拆分超长打印文件）、`DX-45(1)`（AST 结构化常规调用边取代 `regular_calls` 文本回扫）与 `DX-42`（`SKILL.md` `FixedArray<Struct, N>` 示例及 `bounds/` 展开槽位与纯叶子辅助收敛）；三阶段逐字节一致、12 项核心套件与 2× 空载烟测全绿。

- **验证指标**：`w604-stage2 == w604-stage3` 逐字节一致（`17,499,168 B` / `16.69 MB`，`SHA-256 b967da9117c534d1b6356aad1aa6fd74e3e64908fbc484e365ef73c1c502280b`）；`main.pkg.yaml` 生成 Zig **`37.56 MB`**（`idx=2319`，`op=103927`）；`packages/cli`、`packages/pkgs`、`-Dgenerated-partitions=0`（`Debug`）与三批 `packages/test` 12 项核心目标全绿（含 `test-mut`、`test-cz1`、`test-bounds-proof`、`test-midend-opt`、`test-pipeline`、`test-ownership-contracts`、`test-bt17`、`test-zc-zero-copy`、`test-state-runtime` `33/33`、`test-std-bundle` `7/7`、`test-dx123`、`test-rt-debug`）；2× 空载隔离 `smoke_stage1.py` **`wall=10.69s / 10.73s`、`max_rss=630 / 625MB`、`ast_check=PASS (34 files)`、`STAGE1_SMOKE=PASS`**。
- **核心改动**：
    - `DX-47`：在 `packages/core/src/function_table/const.zx` 统一导出 `mut_multi_param_bit` (`0x80000000`) 与 `mut_max_params` (`31`)，清除三处重复定义与硬编码 `31`，修正 `mut_limit_message` 并补 1 `mut` + 31 只读参数负测。
    - `DX-46`：为 `statements` 与 `binding` 链路贯通 `constant_synthetic`（`user=0`/`temp=1`/`native_result=2`，含 `scope/bindings` 与 `object_update/emit` 临时标记），删除 `scan_function.zx` 前缀猜测与 `"native_result"` 字符串比较，拆分 `expand_chunks.zx`/`scan_function.zx`（均 `<= 298L`）并补同名 `value_x`/`index_0` 与来源标记单测。
    - `DX-45(1)`：`PureAstBundle.collectRegularCalls` 结构化提取常规调用边并随 `"rendered-v2"` 缓存序列化，物理删除 `regular_calls/{scan_one,scan_slice,scan_column,last_quote}.zx` 与 `ScanTask` 文本扫描。
    - `DX-42`：补充 `SKILL.md` §2.9 `FixedArray<Struct, N>` + `loop` 原地写示例，将 `bounds/witness_{ops,cond,upper,step}.zx` 手工槽位改用 `FixedArray` 并收敛共享纯叶子辅助（全部 `<= 294L`，`witness.zx` 保持不依赖求解器）。
- **diff 摘要**：`PROD_ZIG +339/-349 NET=-10`、`SEED_NET=+0`、新增零越界、全部 `.zx/.rx <= 360L` 且 `unref = 0`；下一步按 `HANDOFF.md` 推进 Plan 605 `BS-2`（单分片单文件与消除 `original/` 双树），随后衔接 `MVS-5..7` 与 `DX-44`。
