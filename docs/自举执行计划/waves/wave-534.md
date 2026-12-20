# Wave 534：晋升 `w534-stage3`、退场 12 个旧 `FS-1` Zig/接口文件并 100% 收口 `FS-1`

**结论**：对照 [plan-534.md](../plans/plan-534.md) 修复 4 项根因（`Kind.Vector` `return_only`、分片扫描 `ast_rows`/`lowering_host` 原生引用、`abi_state` 入参借用守卫、`qualify.zx` 迭代化及 Debug `-fstrip` 混编崩溃），完成三阶段不动点晋升 `w534-stage3`，物理删除 12 个旧 `FS-1` `.d.zx`/`.zig` 文件并清零 `zxc_string`/`generated_string`，全面勾选完成 `FS-1`。

- **产物与指标（`--diagnosis-gate`）**：`stage2 == stage3` SHA-256 `8778ce97fa7a2d181d6d2ae739721ed43de66396062ecc7ddc9063355848c8db`，体积 `12.63 MB`（`13,239,440 B`，较 `w532-stage3` `+0.13 MB`，距 `13.00 MB` 余 `0.37 MB`）；段分布 `__TEXT.__text=12,114,308 B`、`__TEXT.__const=651,900 B`；隔离冒烟首跑冷抖动 `12.07s/411MB`（略超 `12.00s`），随后连续 3 轮稳态 `STAGE1_SMOKE=PASS`（`10.89s/410MB`、`10.90s/409MB`、`10.88s/408MB`，较 `w532-stage3` `10.45s/392MB` 约 `+4.1%` / `+17MB`）。
- **根因修复**：
    - `packages/genz/src/analysis/uniqueness/return_only_types.zx`：补齐 `Kind.Vector` 判定，消除 `std:simd` 调用误标非 `return_only` 引起的只读借用冲突。
    - `packages/compiler/src/backends/zig/output/type_shards/scope/scan.zx`：导入 `ast_rows`/`lowering_host` 时同样保活 `zxc_abi.native` 与 `layouts`。
    - `packages/genz/src/analysis/tasks/parallel/execute/call/build.zx`、`packages/genz/src/zx/expressions/requests.zig`：`abi_state` 下排除 `caller_borrow_input`/`allow_borrow_input`，避免向 `*const` 形参按值传递。
    - `packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx` 与 `packages/compiler/build.zig`：重写为扁平迭代 SoA 工作表消除 Debug 128 KB 递归栈溢出；`-Odebug` 下禁用 `-fstrip` 避开 Zig 0.17.1 LLVM `DIBuilder` SEGV。
- **退场与测试迁移**：物理 `git rm` `packages/std/interfaces/{float,encoding,integer,string,bytes}.d.zx` 与 `packages/std/src/{float,encoding,integer,string,bytes}.zig`、`bytes/{find,reader}.zig`（保留 `bytes/fast.zig`）；清理 `std`/`compiler`/`cli`/`pkgs`/`test` 全部 `zxc_string`/`generated_string`；新增 `encoding_zx`/`bytes_zx`/`string_zx` 纯 ZX 测试桥接（`encoding-resources` 独立并共享 `zxc_standard`）并在 `ownership/returns_test.zig` 补齐 `Kind.Vector` 与 `abi_state` 回归用例。
- **Verify**：`compiler`（`ReleaseSmall`）、`pkgs`（`ReleaseSmall`）、`cli`（`ReleaseSafe -j1`）、`test-ergonomics`（Debug）、`test-standard-resources`（`ReleaseSmall -j1`，HTTP 70/70、stdio 50/50、`encoding-resources`、`standard-resources`、`standard-bitset` 4/4）、`test-standard-runtime`、`test-standard-bytes-scan`、`test-ownership-contracts`、`test-toolchain`（8/8）、`test-library-publish`、`unref=0`（`manifests=7, all=13360, reachable=13828, exports=11351`）、`REPO_RULES=PASS`、`format.mjs --check` 全绿。
- **Diff**：删除 12 个旧 `FS-1` 文件；更新 `genz` 4 文件、`compiler` 5 文件、`std`/`cli`/`pkgs` 构建 wiring、`test` 构建/桥接与回归用例，勾选完成 `FS-1`。
