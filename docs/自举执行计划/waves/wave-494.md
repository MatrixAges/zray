# Wave 494: `std:querystring` / `std:url/search_params` 纯 ZX 自举、编译器与 CLI 子系统迁入及内存安全修复

**结论**：对照待办计划 [plan-494.md](../plans/plan-494.md) 分 3 轮完成 7 个完整模块/子系统（`M1`–`M7`）的端到端自举，累积新增生产 `.rx`/`.zx` **3,269** 行（有效净增 **1,892** 行），引导器保持 `12.86 MB`（`10.72s` / `332 MB`），`AUDIT=PASS POW=PASS`。

- **Plan & Metrics**: [plan-494.md](../plans/plan-494.md) · `PROD_RX_ADD=+3269` · `EFF_RX_ZX=+1892`（`new_files=49`, `unref=0`）· `SEED_NET=+0` · `STAGE1_SMOKE=PASS`（`wall=10.72s`, `max_rss=332MB`, `bin=12.86MB`）

## 工作量证明与按模块验证

- **第一轮标准库整模块纯 ZX 迁移（`M1`–`M2`）**：`packages/std/src/querystring/`（UTF-8 前缀修复、`escape`/`unescape`、`parse`/`parseWith`、`stringify`/`stringifyWith`）与 `packages/std/src/url_search_params/`（表单编解码、`edit/*`、`query/*`、UTF-16 码元稳定归并排序）接入 `"kind": "source"`，并补齐 `zx/modules/binding` 与 `mixed/imports` 对源码汇总入口默认命名空间导入支持（`packages/test` `test-library-link` **47/47**、`test-querystring` 与 `test-url-search-params` `runtime-standard` **57/57**、`test-standard-url-querystring` 语义/UTF-16/OOM 全过、`compiler test` 全过）。
- **第二轮编译器与 CLI 高内聚子系统迁移（`M3`–`M6`）**：`prepare.zig` `<Dispatch>`/`<Emit>`/`<Provider>` 校验与作用域解析迁入 `prepare/synthetic/`（接入 `RxPrepareFlow`）；`unreferenced.zig` ZX 导入头筛选、RX 别名扫描与多报告合并去重迁入 `zx/modules/unreferenced/`（接入 `Unreferenced`）；`state_hooks.zig`/`effect_hooks.zig` Hook 元数据展平、边匹配、绑定过滤、Helper/Listener 注册规划与包装签名构型迁入 `rx/analysis/state_hooks/`（接入 `RxListenerOp`）；`cli/loop_copy.zig` 检查计划、源码解析与结果聚合迁入 `cli/loop_copy/`（`zxc-bootstrap` `0.00 MB` 增量；`compiler test`、`cli test+build`、`test-rx-cli` **33/33** E2E + **16/16** Store、`test-rx-inference`、`test-loop-string-copy` 与 `ReleaseSmall`/`ReleaseSafe` `state-tests` **119/119** 0 泄漏 0 崩溃全过）。
- **第三轮状态规划与适配类型字段构型（`M7`）**：将 `app_state/extra_type.zig` 额外字段过滤/`ids`/`entities` 校验与 `app_state.zig` 源码片段位置、片段规范与元数据规划迁入 `app_state/metadata.zx`、`prepare.rx` 与 `adapter_ir/`（`compiler test`、`test-state` **119/119**、`test-rx-inference` 全过）。
- **在途预清理（`M0`）与底层修复**：保留规则切换前 `M0` 重复辅助收敛（不计入核心工作量），同步修复 `semantic_cache/native.zig` 缓存复用意外漏释放、`mixed/zx.zig` `MixBatch.Slot` 栈指针悬空、`core/function_table/storage.zig` `append` 扩容重分配悬空、`runtime.zig` `zxc_string` 接线与 `audit_wave.py` 中文计划路径识别；全仓 touched 目录 `zxc lint` 0 错、`REPO_RULES=PASS`、`npm run test:rules` **49/49**。
