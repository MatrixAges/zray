# Wave 390: S3b-2b 应用级 `createRef` / `$ref.*` Zig 运行时与宿主生命周期收口

**结论**：完成 `S3b-2b` 应用级 `createRef` / `$ref.*` 编译器 `init`/`dispose` 合成、借用 `Output` 类型导出、`genz` 运行时代码生成（`RefLock`、宿主借用 `Refs` 初始化、双重检查懒加载 `ensureRef_<i>`、`defer` 逆序 `disposeRefs()`、非 `sync` 读写串行化与 `ReadOnly` `<Parallel>` 并发放行）及 `cli`/`node`/Zig 宿主能力传播与 E2E 验证；将 9 处 `genz` `loop` 条件分支抽取为私有辅助函数回收约 160 KB 二进制体积，通过 `smoke_stage1`、`Tier 1 12/12`、`test-state-runtime`（20/20）、`test-state`、`test-native-declarations`、4 清单 `ownership`、`report_unreferenced` 与 `26/26 test_repo_rules`。

- **Smoke**: `bin=12.86 MB`, `wall=8.13s`（独立与 Tier 1 `[2/12]` 均 `8.13s`), `max_rss=277MB`
- **Verify**: `Tier 1 12/12 PASS (502.0s)`, `test-state` + `test-state-runtime`（20/20）+ `test-native-declarations` 全过, 4 清单 `ownership=PASS`, `unref 0f/0e (12469/12524)`, `test_repo_rules 26/26 OK`, `AUDIT=PASS`, `REPO_RULES=PASS`

## 核心改动

- **编译器 `$ref.*` 合成、链接与发布**：`synth_ref_model.zx` / `synth_ref_init.zx`（`facade.rx`）合成 1-to-1 `init`/`dispose` 源码；[compile_ref_init.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/store/compile_ref_init.zig) / `ref_init_analyze.zig` / `ref_init_imports.zig` / `registry.zig` 分析借用与自有 `ref` 并将借用 `type_only` 模块的 `Output` 导出；`backends/zig/`（`ref_initializer.zig`、`ref_prog_emit.zig`、`ref_fn_support.zig`、`slice_writable.zx` 等）屏蔽 `ref` 槽位可写位并发布可达 `ini_*` / `fn_*` 模块。
- **`genz` `$ref.*` 生命周期与并发安全**：新增 `store/refs/`（`lock.zx`、`borrowed.zx`、`ensure.zx`、`dispose.zx`、`build.rx` 等）、`storage/refs_{consts,fields}.zx`、`request/execute/read_ref_slot*.zx`、`adapter/read_ref_slot*.zx` 及 `host/{cli,node}` 能力检测；跳过 `$ref.*` 的 `epoch` 提升/撤离与事务暂存，在请求边界与错误路径双释放 `ref_sync_lock`，并将 9 处带分支的 `loop` `next` 抽取为平铺辅助函数消除结构体拆包膨胀。
- **单元与三端 E2E 测试**：[use_ref_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/state/use_ref_test.zig) 补齐代码生成单测，[runtime_e2e_test.ts](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/state/runtime_e2e_test.ts) 与 `ref_host_gen.zig` 覆盖 CLI 懒初始化/能力 `io`/逆序释放/失败回退、`ReadOnly` `<Parallel>` `Pool`、Node 插件跨请求句柄复用及 Zig 宿主借用/缺少 `.refs` 编译期报错。
- **Diff**: 生产 `.zig` `+318L`（`+326 -8`，单文件最大 `+47L`：`ref_initializer.zig +47`，`compile_ref_init.zig` / `ref_init_analyze.zig` / `ref_init_imports.zig` 各 `+45`）；编译器与 `genz` 新增 16 个纯 `.zx`/`.rx` 模块（`EFF_RX_ZX=+1701`）。
