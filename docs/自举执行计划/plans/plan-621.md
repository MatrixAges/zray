# Plan 621: DX-59 收口（纯 ZX `collect_root_types`、BLAKE3 `.types` 指纹、`library.zig` 统一裁剪、`mem_runtime` 拷贝门控细化与回归验证）

- **状态**: 已完成
- **基线**: `5436cac9c` (`w620-stage3` = `.zig-cache/verification-tmp/w620-stage3/bin/zxc-bootstrap`)
- **目标**: 闭环 `docs/todos_self_hosted.md` 中 `DX-59` 全部 3 项并协同 `CZ-4` 裁剪过度生成的 `mem.copy` 辅助分支与 `copyBytes*` 定义。

## 待办清单

- [x] **Track 621-A（`DX-59.1`：纯 ZX `collect_root_types.zx` + BLAKE3 `.types` `reachable_types` + `library.zig` 统一裁剪）**
    - `--owns`: `packages/genz/src/analysis/types/definitions packages/genz/src/zx/modules.zig packages/compiler/src/backends/zig/fingerprint packages/compiler/src/backends/zig/cache.zig packages/compiler/src/backends/zig/library.zig`
    - [x] 新增 `packages/genz/src/analysis/types/definitions/collect_root_types.zx`，迁移 `modules.zig` 原 `collectRootTypes` 中符号/表达式/契约/函数/stores/native_namespaces 遍历到纯 ZX。
    - [x] `bundle_model.zx`、`reachable_types.zx`、`build.rx`、`mem_origin.zx`、`mem.rx`、`runtime_needs.zx` 替换为 `extra_root_types?: u32[]` 与 `reachable_types?: bool[]`（删除 FNV-1a `typesHash`），向 `programNeedsMem` 透传 `reachable_types`。
    - [x] `packages/genz/src/zx/modules.zig` 物理删除 `collectRootTypes`（56L），只保留最小 `extraRootTypes`，并从 `RuntimeNeeds` 返回 `reachable_types`。
    - [x] `packages/compiler/src/backends/zig/fingerprint/{model.zx,types_bundle/state.zx}`、`cache.zig` 将 `.types` 指纹中的 `types_hash: u64` 替换为直接编码进 BLAKE3 的 `reachable_types?: bool[]`。
    - [x] `packages/compiler/src/backends/zig/library.zig` 统一 `file_imports` 与 `!file_imports` 两条路径的 `prune_types = entries.roots.len <= 1` 与 `type_program` 口径。

- [x] **Track 621-B（`DX-59.2`：`mem_runtime` 拷贝门控细化）**
    - `--owns`: `packages/genz/src/analysis/mem_runtime`
    - [x] `program_needs_mem.zx` 将 `MemNeeds` 细分为 `{ copy, copy_bytes, copy_fixed, eql, order, sort }`，接收 `reachable_types?: bool[]`，修正 `has_bytes`/`needsEquality` 字节元素判定并按具体列表操作精确点亮 `copy_bytes` / `copy_fixed`。
    - [x] `emit_fixed_len.rx`（`copy_fixed || eql`）、`emit_copy.rx`（`copy || copy_bytes || copy_fixed`）、`copy_bytes_medium.zx`（`copy_bytes || copy_fixed`）、`copy_bytes_fixed.zx`（`copy_fixed`）、`copy_bytes.zx`（`copy_bytes`）、`prepare.zx` 与 `copy.zx`（按 `copy_bytes`/`copy_fixed` 条件发射分支）完成按需生成。

- [x] **Track 621-C（`DX-59.3` & 回归测试）**
    - `--owns`: `packages/test/tests/midend/cz1_compact_codegen_test.zig packages/test/tests/incremental/module_generation/cache_test.zig`
    - [x] `cz1_compact_codegen_test.zig` 新增非 `<State>` 内联结构体列表嵌套 `List` 视图一致且无 `viw_` 别名的端到端测试。
    - [x] `cz1_compact_codegen_test.zig` 新增 `push`-only 省去 `copyBytesFixed`、非字节 `appendSliceAssumeCapacity` 省去 `copyBytes`/`copyBytesFixed`/`copyBytesLarge`、`u8[] concat` 保留 `copyBytesFixed` 的编译执行测试。
    - [x] `cache_test.zig` 新增 `.types` 指纹在 `push -> concat`（`copy_fixed` 翻转）时失活重建的测试。

- [x] **串行集成与整波验收**
    - [x] 格式与静态检查、`w621-stage1` 自举、`packages/{test,compiler,pkgs,cli}` 与根构建全通
    - [x] 三阶段字节一致（`w621-stage2 == w621-stage3`）、空闲 `smoke_stage1.py` ×3 与产物指标核查
    - [x] `format:check`、`test:rules`、`check_repo_rules.py`、`audit_wave.py --wave-gate --unreferenced-bin`
    - [x] 清理过期产物并更新 `.cleanup-keep`、`docs/todos_self_hosted.md`（勾选 `DX-59`）、`wave-621.md`、`HANDOFF.md`，全量提交推送
