# Wave 605: `BS-2` 单分片单文件 `functions.zig` 合流、`original/` 消除与跨 Arena 逃逸修复

**结论**：完成 `BS-2`（将数千碎片 `mod_*.zig` 合流为单文件 `functions.zig` 与 `part_k/functions.zig`、清除 `original/` 双树与 `zxc_comptime`），并同步修复 `Debug` 模式下跨 Arena 暂存区 `inline_buf` 误释放导致的对齐崩溃及切换 Codex 执行者至 `fast` 档；三阶段自编译逐字节一致、`Debug -p0/-p4`、13 项核心测试套件与 2× 空载烟测全绿。

- **验证指标**：`w605-stage2 == w605-stage3` 逐字节一致（`17,482,288 B` / `16.67 MB`，`SHA-256 f3b654ea17e8021739c96d2e24090883a390c60b81380a1481b85a203a59142b`）；`main.pkg.yaml` 四分区输出 **`7,382 -> 182` 文件**（**-97.5%**，`mod_*.zig=0`、`original/=0`、`write=872->690ms`），无分区 **`6,382 -> 159` 文件**（`write=466->289ms`），双模式 `zig ast-check` 全过；`packages/cli`、`packages/pkgs`、`Debug -p0/-p4`（`395/395`）与 13 项 `packages/test` 目标全绿；2× 空载 `smoke_stage1.py` **`wall=10.50s / 10.56s`、`max_rss=621 / 620MB`（vs w604 `-6/-8MB`）、`write=280ms`、`STAGE1_SMOKE=PASS`**。
- **核心改动**：
    - `packages/genz/src`：为 `Names` 透传 `shard_functions`，新增 `ast/builder/wrap_module.zx`（`pub const mod_X = struct { ... };`）与 `partition/shard_header.zx`（`const zx_fns = @This();`），按需绑定入口 `zx_fns`、`public_exports` 指向 `@import("functions.zig")`、三形态识别 `collectRegularCalls`，并移除 `stub/` 对 `zxc_comptime` 的依赖（保留 `zxc_bridge.import`）。
    - `packages/compiler/src/backends`、`build/parser.zig` 与烟测脚本：移除 `functionFileNames` 与 `LibraryFunctionFileNames`，将 `shard_functions` 纳入 `cache`/`fingerprint`，按 `bodies+copies` 在前 `stubs` 在后合成 `part_k/functions.zig` 与根 `functions.zig`，删除 `original/` 生成链与 `zxc_comptime` import，并更新 `smoke_stage1.py` / `test_verify_scripts.py`（9/9 通过）。
    - `packages/genz/src/analysis/uniqueness/order/placement/{cross_arena,placement}.zx`：增加正向 `owned`/`func_escape` 与 `block_scratch` 闭环，阻止 outer `allocator` 拥有的缓冲流入 `zx_scratch_allocator` 调用/原地写导致 `Arena.free` 误入 `free_heads`。
- **diff 摘要**：清理陈旧构建目录、`w605-stage3` 晋升为新基线、全部 `.zx/.rx <= 360L`、零新增越界；下一步按 `HANDOFF.md` 推进 `RSS-1a`（削平 `617MB` 峰值）/ `BS-1a`（预编 `libzxc_rt_base.a`）与 `DX-48`。
