# Plan 623: DX-60 诊断、测试夹具卫生与单文件 `copyBytes` / `use_simd` 裁剪收口

## 目标与依据

- 关闭 [终局自举任务清单](../../todos_self_hosted.md) 中 `DX-60`（精准 `spacing` 分类提示、`cz1` 非琐碎内嵌用例 `.zx` 独立 fixture 化、`reserve_buffer.zx` 切换 `@memcpy` 收紧非字节列表 `copy_bytes` 门控并接通单文件 `build_abi_input.zx` 可达根收集，使无字节切片的非字节列表扩容消除冗余 `copyBytes*`/`use_simd`）。
- 延后 `CZ-4` 死 `val_* = Slice(...)` 与 `pub fn Slice` 按需裁剪至 Plan 624（经核实需联动 `construct_state.zx` 去无用 `val_*`）。

## 并发互斥轨道

- [x] **Track 623-A**（`--owns "packages/genz/src/analysis/growth/declarations packages/genz/src/analysis/mem_runtime/program_needs_mem.zx packages/genz/src/analysis/module/workflow/execute/driver/build_abi_input.zx"`）
    - [x] `reserve_buffer.zx`: 将 `mem.copyBytes(dst_prefix, src_prefix)` 替换为 `@memcpy(dst_prefix, src_prefix)` 并移除无用 `path` 导入。
    - [x] `program_needs_mem.zx`: 将 `copy_bytes: in.has_growth` 收紧为 `copy_bytes: in.has_growth && types.has_bytes`。
    - [x] `build_abi_input.zx`: 在单文件 `!shared_types` 编译模式补齐 `extra_root_types` 收集（对齐 `modules.zig:extraRootTypes`），让 `reachable_types` 过滤未用内置标量，消除非字节列表扩容中冗余的 `use_simd`/`Vec16`/`copyBytes*`。
- [x] **Track 623-B**（`--owns "packages/lint/src/source"`）
    - [x] `entry.rx` + `first_edit.zx`: 传入 `{ source, ordered, header, body, edits }` 分类识别首条违规来源，按增删空行数差异返回 7 种零堆分配 `.rodata` 静态分类诊断文案（规避 `source.zig` `arena.deinit()` 后悬垂引用）。
- [x] **Track 623-C**（`--owns "packages/test/tests/midend/cz1_compact_codegen_test.zig packages/test/tests/midend/fixtures/cz1 packages/test/tests/formatting/zx/imports/fixture.zig packages/test/tests/formatting/zx/imports/cli_test.ts packages/test/tests/formatting/zx/imports/runtime_test.ts packages/test/tests/formatting/zx/imports/groups_test.zig package.json"`）
    - [x] `cz1_compact_codegen_test.zig` + `fixtures/cz1/*.zx` + `package.json`: `compileZx` 打印 1-based `line:col` 与出错行，将非琐碎 `CZ-3`/`DX-59`/`DX-60` 用例抽至 6 个 `fixtures/cz1/*.zx`（纳入 `format:zray`），更新 `DX-59`/`DX-60` 验证纯非字节 `u64[]` push 消除 `copyBytes*`/`use_simd`、`u8[]` push 保留并运行全绿。
    - [x] `tests/formatting/zx/imports/`: 同步精确 `spacing` 文案并在 `groups_test.zig` 覆盖 `ordered` / `header` / `body` 全部细分诊断及 `span`。

## 串行集成与验收

- [x] 主控构建 `w623-stage1` 并验证 `packages/test` 全部 14 个核心套件（含 `test-cz1` 与 `test-zx-import-order`）、`packages/compiler`、`packages/pkgs`、`packages/cli` 与根 `zig build`。
- [x] `w623-stage2 == w623-stage3` 三阶段 SHA-256 一致、3× 空载 `smoke_stage1.py`（`<= 12s`），更新文档、清理产物并统一提交推送。
