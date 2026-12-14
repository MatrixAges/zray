# Wave 385: 全仓有副作用 std 调用迁移至 `use*` Hooks 与 45 项裸导出移除（S2 第二波-a）

**结论**：完成 `packages/{compiler,genz,cli,test}` 内全部裸有副作用 `std:*` 调用向 `use*` 能力 hooks 的结构化迁移（`cli` 抽取 8 个共享 `cli/standard/fs/*.zx` 原子包装并清理 12 个侧效 `index.zx` 转发导出），更新 `packages/std/src/` 4 个 `.zig` 的 `api.__zx_cap_*__<fn>.Input` ABI 引用并移除 `packages/std/interfaces/` 中全部 45 项裸有副作用声明；全部 Tier 1、ownership、`test-state`、`test-standard-resources`、`test-process-entry`、`test-gateway` 与 E2E 测试通过（`S2 收口` 待下波 clean-cache 三阶段 `stage0` 晋升后勾选）。

- **Smoke**: `bin=12.72 MB`, `wall=8.06s`（`smoke_stage1`; Tier 1 复测 `8.15s`), `max_rss=275MB`（Tier 1 `276MB`），沿用固定 `w384-stage3` `stage0`
- **Verify**: `Tier 1 PASS`（12/12, `144.7s`），`ZXC_CHECK_OWNERSHIP=1` 四包（`main`/`execution`/`io`/`host`）全 `total=0`，`--standard-abi PASS`，`test-state 74/74`，`runtime_e2e 17/17`，`test-standard-resources PASS`（含 HTTP `70/70`、stdio `50/50`），`test-process-entry 46/46`，`test-gateway 90/90`，`loop_policy 2/2`

## 核心改动

- **`compiler` / `genz` / `cli` `use*` 迁移**：将 `compiler/src`、`genz/src` 与 `cli/src` 全部直调 `.zx`（共 34 个文件）迁至 `useFs()` / `useChildProcess()`；在 `packages/cli/src/cli/standard/fs/` 新增 8 个共享 `useFs()` 原子单元并改写 26 处 `.rx` `<Call>` 直连目标，消除 12 个 `index.zx` 上的裸 `std:fs` 转发导出并删除空桶 `cli/library/inventory/read/index.zx`。
- **`std` ABI 引用与移除 45 项裸有副作用导出**：更新 `packages/std/src/{crypto/blake3,fs/directories,fs/files,fs/paths}.zig` 共 8 处 `api.__zx_cap_*__<fn>.Input` 引用；删除 `packages/std/interfaces/fs/{files,directories,paths,metadata}.d.zx` 并收敛 `modules.json`，同步移除 `{process,child_process,http,time,crypto,crypto/blake3}.d.zx` 全部 45 项裸有副作用 `export declare function`。
- **测试套件迁移与值优先 ABI 补齐**：迁移 `packages/test/` 全部 fixture（`runtime/{gateway,http,process_entry,stdio}`、`rx/runtime/{io,store}`、`standard/resources`、`cli_test.ts` 与 `effect_rows_test.zig`），并顺手修复 `test-standard-resources` 中遗留的 `metadata_test.zig:21`（`!std.meta.eql`）与 `child_process/allocation.zig` 值传递调用。
- **Diff**：未修改任何核心编译器/Genz 运行时手写 `.zig`；仅 `packages/std/src/` 4 文件更新 ABI 前缀净行 `0`（`+8/-8`），其余为 `.zx`/`.rx` 自举源码、`.d.zx` 接口、测试与本波文档。
