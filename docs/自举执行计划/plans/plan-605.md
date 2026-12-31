# Plan 605: `BS-2` 单文件分片函数输出与 `original/` 双树消除

> **关联任务**：[todos_self_hosted.md](../../todos_self_hosted.md) `BS-2`（参考设计：[zx_build_speed_architecture_plan.md](../../zx_build_speed_architecture_plan.md) §`BS-2`）
> **基线 `stage0`**：`.zig-cache/verification-tmp/w604-stage3/bin/zxc-bootstrap`（`16.69 MB` / `17,499,168 B`, SHA-256 `b967da9117c534d1b6356aad1aa6fd74e3e64908fbc484e365ef73c1c502280b`）

## 并发执行轨道（严格互斥 `--owns`）

- [x] **Track 1 (`w605-t1-bs2-genz-shard-emit`)**：`packages/genz/src` 分片函数结构化命名、模块包装与 `zxc_comptime` 桩清理
    - `--owns`: `packages/genz/src`
    - 跨轨契约与实施要点：
        1. `packages/genz/src/zx/modules.zig` 在 `Names` 增加 `shard_functions: bool = false`；`lower.zig`（含 `entryRendered`/`functionRendered`/`lowerTypeOnly`）与 `lower_state/driver.zx`、`analysis/module/workflow/execute/`、`analysis/functions/body/execute/` 透传 `shard_functions: bool`（与 `type_names` / `function_modules` 同轨）。
        2. 当 `shard_functions == false`（如未启用分文件输出的小库调用）保持现有 `@import("mod_X.zig").call` 行为完全不变。
        3. 当 `shard_functions == true`：
            - 新增结构化 AST 包装原语（如 `ast/builder/wrap_module.zx`，复用 `wrap_namespace` 约定与结构化 AST builders）将单个函数模块包入 `pub const <mod_name> = struct { ... };`。
            - 函数模块内跨函数引用改发 `zx_fns.<mod_name>.<variant>`（`call` / `callValue`）；入口模块仅在真实调用 ZX 函数时在顶部绑定 `const zx_fns = @import("functions.zig");`（避免未引用 `const` 触发 Zig 编译报错）；`public_exports/` 导出项改为 `@import("functions.zig").<mod_name>.call`。
            - `PureAstBundle.collectRegularCalls`（`packages/genz/src/render.zig`）同时识别 `zx_fns.<name>.call`、`@import("functions.zig").<name>.call` 与既有 `@import("mod_X.zig").call`。
            - 为 `analysis/partition/` 增加分片头结构化 AST 导出原语（产出 `const zx_fns = @This();`）。
            - `analysis/partition/stub/` 彻底移除 `zxc_comptime` 引用，并恢复 `@import("zxc_bridge").import(@import("zxc_signatures").<fn>.<variant>, "<fn>_<variant>")` 包装为 `pub const <mod_name> = struct { pub const <variant> = ...; };`（直接内联 `@import("zxc_signatures")` 与 `@import("zxc_bridge")`，不生成前置别名以保持 `type_shards/scope/scan.zx` 线性扫描兼容性）。清理不再需要的 `partition/root/indexed*`。

- [x] **Track 2 (`w605-t2-bs2-backend-single-file`)**：`packages/compiler/src/backends`、`packages/compiler/build` 与脚本单文件 `functions.zig` 合流及 `original/` 消除
    - `--owns`: `packages/compiler/src/backends`, `packages/compiler/build`, `scripts/smoke_stage1.py`, `scripts/test_verify_scripts.py`
    - 跨轨契约与实施要点：
        1. `packages/compiler/src/backends/zig/library.zig`（`file_imports == true`）设置 `result.names.shard_functions = true` 并直接使用去后缀模块名（`identities.functions`，无 `.zig`）；删除 `functionFileNames` 及仅为其服务的 `backends/facade/` / `library_publication/` 死接口（确保 `unref == 0`）。
        2. `backends/zig/cache.zig` 与 `backends/zig/fingerprint/`（及调用侧签名）将 `shard_functions` 纳入缓存键与指纹因子；保持 `emitLibrary` / `emitLibraryCached`（`file_imports == false`）行为不变。
        3. `backends/zig/partition/` 与 `backends/zig/output/` 将原本逐函数 `mod_*.zig` 合流为结构化拼接渲染的单个 `part_k/functions.zig`（分片模式：分片头 + `bodies` + `copies` 在前、`stubs` 在后）与根 `functions.zig`（无分片单文件模式下装载全部函数；分片模式下仅装载根直属函数，即使为空也按现有空文件契约稳定输出 `const zx_fns = @This();`）；彻底移除 `original/` 双树生成（`inventory/originals.zx`、`tree/*original*` 及调用链）并将 `assembly/placements.zx` 与 `type_shards`、`mirror` 适配到 `functions.zig` / `part_*/functions.zig`。
        4. `packages/compiler/build/parser.zig` 移除 `main` 与 `execution` 生成模块的 `zxc_comptime` import 挂载；核查 `packages/compiler/build/partition/` 无需回指 `original/`。
        5. 更新 `scripts/smoke_stage1.py` 与 `scripts/test_verify_scripts.py`，使 `ast_check` 覆盖根 `functions.zig` 与 `part_*/functions.zig`。

- [x] **补充收敛（跨 Arena 暂存区逃逸健全性修复）**：在 `packages/genz/src/analysis/uniqueness/order/placement/{cross_arena,placement}.zx` 增加正向 `owned`/`func_escape` 与 `block_scratch` 闭环传播，消除跨 Arena `inline_buf` 被 `zx_scratch_allocator.rawFree` 误回收导致的 `Debug` 模式下 `-Dgenerated-partitions=0` 与 `-Dgenerated-partitions=4` 对齐崩塌。

## 主控串行验收清单

- [x] `audit_wave.py --base HEAD --wave-gate --check-serve` 返回 `AUDIT=PASS`（`unref == 0`、全仓 `.zx/.rx <= 360L`、零新增越界、零 `//` 注释）
- [x] `w605-stage1`、`w605-stage2`、`w605-stage3`（`bootstrap-stage test -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）全绿且 `w605-stage2 == w605-stage3` 逐字节一致
- [x] 隔离实测 `main.pkg.yaml` 分片/非分片写出文件数、`write` 耗时与 `zig ast-check` 验证 `BS-2` 目标达标
- [x] `packages/cli`、`packages/pkgs`、`Debug -Dgenerated-partitions=0` 及核心 `packages/test` 套件（含 `test-types-sharding`、`test-library`、`test-mut`、`test-cz1`、`test-pipeline`、`test-ownership-contracts`、`test-state-runtime`、`test-std-bundle`、`test-dx123`）逐一 `-j4` 全绿
- [x] 2× 严格空闲 `smoke_stage1.py` 达标（`wall <= 12.0s`、RSS 历史曲线无继续爬坡、`ast_check=PASS`）
- [x] 产物清理、`.cleanup-keep` 晋升、`todos_self_hosted.md` `BS-2` 勾选 `[x]`、`wave-605.md` / `HANDOFF.md` 更新与英文 `feat(...)` 全量提交推送完成
