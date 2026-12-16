# Wave 458: CB-2c 试点 2 — `SimdMap` 接入 `StringInterner` 与编译器热查找表

**结论**：完成 `[x] CB-2c`：保留全部纯 ZX 索引表不变，扩展 `SimdMap` 补齐 `U32Context`、`empty`、`ensureUnusedCapacity` 与 `getOrPutAssumeCapacity` 并抽出共享 `ControlGroup`；将 `core/bytes/StringInterner`、`core.bytes.Map` 及编译器 `types/resolve`、`modules/project`、`rx/analysis/project/mixed/state` 共 7 张热表迁至 `SimdMap` / 16B SwissTable NEON 探测；`6` 份核心清单输出与 `w454-stage3` 逐字节完全一致，全量回归与静态门禁全绿。

- **Smoke**: `bin=12.79 MB`, `wall=10.08s`, `max_rss=334MB`（`w458-stage1` 自 `w454-stage3` 编出；`infer=2758ms` 较 `2765ms` 持平微降，零 RSS 回退，`STAGE1_SMOKE=PASS`）
- **Parity**: `compiler/{main,execution,host,io}.json` 与 `cli/{main,execution}.json` 共 `6` 份清单由 `w454-stage3` 与 `w458-stage1` 独立产出并对比（排除编译器自身版本指纹 `.zxc-inputs`），生成物与 `.zxc-files` 逐字节完全一致（`PARITY_EXACT=PASS`）
- **Verify**: `packages/simd` `Debug`/`ReleaseSafe`、`packages/compiler test-rx`、`packages/cli` 构建、`packages/test`（`test-arena`, `test-bytes-index`, `test-standard-cli`, `test-rx-cli`, `test-semantic-lint`：`109/109` 步、`10/10` Zig 测试含 `core-string-interner` 分配失败与全套 CLI/LINT JS 测试 0 fail）、`pnpm run test:rules 49/49`、`REPO_RULES=PASS`、`AUDIT=PASS`

## 核心改动

- **`SimdMap` 扩展与共享 `ControlGroup`（`packages/simd/src/{hash_map,root}.zig`, `packages/core/src/{root.zig,bytes/intern.zig,bytes/intern/table.zig}`）**：新增 `U32Context`、`empty`、无溢出越界校验版 `ensureUnusedCapacity` 及 `getOrPutAssumeCapacity`；导出 `core.simd` 并让 `core.bytes.Map` 基于 `SimdMap` 构建；`StringInterner` 改用 `ControlGroup` 16B 控制字组探测并保持确定性 `StringId` 与 OOM 原子性。
- **编译器 7 张热查找表切换（`packages/compiler/src/zx/analysis/types/resolve.zig`, `zx/modules/project.zig`, `rx/analysis/project/mixed/state.zig`, `rx/analysis/module_compile.zig`）**：将 `by_name`、`native_units`、`fn_contexts`、`fn_context_meta`、`provider_identity_fns`、`context_default_fns`、`listener_dispatchers` 全部迁移至 `zx.simd.SimdMap` 并更新对应单测。
- **Diff**: 10 modified（`+272/-117`，`MAX_SINGLE=+43 <= 50`），零 `@ptrCast`、零源码内联 `test`、零 `--serve` 或 worktree 残留。
