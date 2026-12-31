# Plan 583: `BT-4` 测试期分配器三调试开关与零分配 / 零拷贝硬预算断言（Release 零开销）

> 模式：`--diagnosis-gate`（测试/调试态分配器加固与零分配/零拷贝预算门禁；零新语言语法、免重编 `stage0`，生产 `.zig` 零删行且单文件增量 `<= 50`，`ReleaseFast` / `ReleaseSmall` 产物 0 指令开销且字节不变）  
> 基线：`eef661531`，pinned `stage0`：`.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap`（`14.28 MB`，SHA-256 `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`）  
> 方案依据：[docs/blood_as_teacher.md](../../blood_as_teacher.md) §4（`BT-4`）。

## 共享接口契约与唯一归属清单（`AR-31`）

### 共享契约（跨轨道对齐）

1. **调试开关位掩码**（仅在 `comptime (@import("builtin").mode == .debug or @import("builtin").mode == .safe)` 生效，`.fast`/`.small` 编译期彻底裁除，0 指令）：
    - `bit 0 (1)`：`ZXC_RT_SCRUB=1`（释放/reset/rewind/疏散回收写 `0xDD` 毒值，复用前校验全字节仍为 `0xDD`，否则立即 panic）
    - `bit 1 (2)`：`ZXC_RT_NOCACHE=1`（跳过块池/内联缓冲复用，reset 强制释放全部块，单次分配直通底层分配器）
    - `bit 2 (4)`：`ZXC_RT_GUARD=1`（对 `>= std.heap.pageSize()` 大块分配附带前后 `PROT_NONE` 保护页，越界写即时硬件故障）
2. **拷贝计数钩子契约**（仅在 `comptime @import("builtin").is_test` 生效，所有非测试构建与 Release 产物 0 指令 0 字节）：
    - `growth/declarations/` 在 `zx` 命名空间导出 `pub fn copyStats() struct { count: u64, tag: u8, ret_addr: usize }`（`tag`: `1="duplicate"`, `2="copySlice"`, `3="copySliceShallow"`, `4="copyMap"`）；
    - `abi_import.zx` 导出 `pub const zx_abi = @import("zxc_abi");`，使 `allocation_testing.expectZeroCopies(Program, ...)` 可在单文件（`Program.zx.copyStats`）与多文件（`Program.zx_abi.zx.copyStats`）测试下统一读取计数、拷贝类型和 `@returnAddress()` 符号化源码坐标。

| 归属目录 / 文件集合                                                                                                                                                                                                                                                                                                             | 唯一归属轨道                                     | 职责边界                                                                                                                                                                                                                                                                         |
| :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :----------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `packages/core/src/memory`、`packages/test/tests/core/arena_test.zig`                                                                                                                                                                                                                                                           | **Track 583A (`ScratchArena` 三开关)**           | 在 `arena.zig`（纯增量 `z_d=0`）与 `debug_rt.zig`/`guard_pages.zig`（单文件 `<= 48` 行）实现 `ZXC_RT_SCRUB`/`NOCACHE`/`GUARD`，补齐 `arena_test.zig` 单元用例                                                                                                                    |
| `packages/genz/src/ast/declarations/table`、`packages/genz/src/ast/builder/merge_declarations.zx`、`packages/genz/src/analysis/growth/declarations`、`packages/genz/src/analysis/types/definitions/abi_import.zx`                                                                                                               | **Track 583B (`Table.variable` + 拷贝计数钩子)** | 为 `ast/declarations/table` 补齐 `DeclarationsKind.Variable` 支持，在 `growth/declarations/` 接入 `is_test` 拷贝计数与 `copyStats()` 钩子，并导出 `zx_abi`                                                                                                                       |
| `packages/genz/src/analysis/arena_runtime`                                                                                                                                                                                                                                                                                      | **Track 583C (生成 `Arena` 三开关)**             | 在生成 `Arena` 的 `alloc`/`reset`/`deinit` 接入 `comptime (.debug or .safe)` 三调试开关（`SCRUB`/`NOCACHE`/`GUARD`），`.fast`/`.small` 0 指令                                                                                                                                    |
| `packages/genz/src/analysis/store/epoch`                                                                                                                                                                                                                                                                                        | **Track 583D (`State` 三纪元疏散清洗)**          | 新增 `rt_debug_reset.zx` 并接入单根/多根 `State` 纪元回收点（`resetRegionFree`/`drainPending`/`drainSlices`/`resetRegionFreeRoot`/`drainPendingRoot`），在 `SCRUB=1` 时 `0xDD` 清洗 `used_list`/`free_list`、在 `NOCACHE=1` 时强制 `.free_all`                                   |
| `packages/test/tests/support/allocation_testing.zig`、`packages/test/tests/standard/{json,csv,bytes_scan,compress,regex}/execution_test.zig`、`packages/test/tests/rx/runtime/store/memory/reclamation/owned.zig`、`packages/test/build.zig`、`packages/test/build/rt_debug.zig`、`packages/test/tests/runtime/rt_debug_test.*` | **Track 583E (零分配/零拷贝断言与试点接入)**     | 实现 `CountingAllocator`、`expectZeroHeapAllocs`/`expectZeroHeapAllocsWith`、`expectZeroCopies`（打印违约拷贝与符号化坐标），接入 5 个 `std:*` 套件 + `State` 疏散测试，新增 `test-rt-debug` 覆盖三开关（含子进程保护页故障与写后复用 panic）、负向预算测试与 Release 零开销校验 |

## 严格互斥并发轨道与待办清单

### Stage 1（并发执行）

#### Track 583A (`BT-4`)：`core/memory` `ScratchArena` 三调试开关

- **OWNS**: `packages/core/src/memory`, `packages/test/tests/core/arena_test.zig`
- [x] 新增 `debug_rt.zig`、`arena_debug_hooks.zig`、`guard_pages.zig` 与 `guard_registry.zig`（每个文件 `<= 47` 行）并以纯增量（`z_d == 0`, `arena.zig +48/-0`、`root.zig +1/-0`）接入，实现 `ZXC_RT_SCRUB=1`、`ZXC_RT_NOCACHE=1`、`ZXC_RT_GUARD=1`（`.fast`/`.small` 编译期零指令）
- [x] 在 `arena_test.zig` 补齐 `SCRUB` 写后毒化/校验、`NOCACHE` 禁复用与 `GUARD` 大块分配释放测试

#### Track 583B (`BT-4`)：`genz` 声明表变量支持、`ReturnAddress` 内建与 `growth` 测试态拷贝计数钩子

- **OWNS**: `packages/genz/src/ast/declarations/table`, `packages/genz/src/ast/builder/merge_declarations.zx`, `packages/genz/src/analysis/growth/declarations`, `packages/genz/src/analysis/types/definitions/abi_import.zx`, `packages/genz/src/ast/rows/expressions.d.zx`, `packages/genz/src/printer/model/token.zx`, `packages/genz/src/printer/expression/builtin.zx`, `packages/genz/src/printer/text/token/names.zx`, `packages/genz/src/printer/text/token/names/const.zx`
- [x] 扩展 `ast/declarations/table`（`variable.zx`）与 `merge_declarations.zx` 支持 `DeclarationsKind.Variable`
- [x] 在 `growth/declarations/` 接入 `is_test` 拷贝计数钩子（`duplicate`/`copy_slice`/`copy_slice_shallow`/`copy_map`）与 `copyStats()` 导出，并在 `abi_import.zx` 导出 `zx_abi`
- [x] 在 `genz` AST/printer 补齐 `ExpressionsBuiltinName.ReturnAddress`（`@returnAddress`）枚举与打印映射，确保 `record_copy.zx` 编译通过

#### Track 583E (`BT-4`)：`allocation_testing` 硬预算断言、6 套件试点与 `test-rt-debug`

- **OWNS**: `packages/test/tests/support/allocation_testing.zig`, `packages/test/tests/standard/json/execution_test.zig`, `packages/test/tests/standard/csv/execution_test.zig`, `packages/test/tests/standard/bytes_scan/execution_test.zig`, `packages/test/tests/standard/compress/execution_test.zig`, `packages/test/tests/standard/regex/execution_test.zig`, `packages/test/tests/rx/runtime/store/memory/reclamation/owned.zig`, `packages/test/build.zig`, `packages/test/build/rt_debug.zig`, `packages/test/tests/runtime/rt_debug_test.zig`, `packages/test/tests/runtime/rt_debug_test.ts`
- [x] 在 `allocation_testing.zig` 实现 `CountingAllocator`、`expectZeroHeapAllocs`/`expectZeroHeapAllocsWith`、`expectZeroCopies`（符号化源码坐标打印）
- [x] 将预算断言接入 `std:json`、`std:csv`、`std:bytes_scan`、`std:compress`、`std:regex` 及 `State` 疏散测试，新增 `test-rt-debug` 覆盖三调试开关、负向失败测试与 ReleaseFast/ReleaseSmall 零开销核验

### Stage 2（Track 583B 完成后并发执行）

#### Track 583C (`BT-4`)：生成 `Arena` 三调试开关

- **OWNS**: `packages/genz/src/analysis/arena_runtime`
- [x] 在 `arena_runtime/declarations/` 接入 `comptime (.debug or .safe)` 三调试开关（`SCRUB`/`NOCACHE`/`GUARD`），保持实例布局不变，`.fast`/`.small` 编译期零指令

#### Track 583D (`BT-4`)：`State` 三纪元疏散 `SCRUB` / `NOCACHE` 清洗

- **OWNS**: `packages/genz/src/analysis/store/epoch`
- [x] 新增 `rt_debug_reset.zx`、`rt_debug_flags.zx`、`rt_scrub_list.zx`、`reset_call.zx` 并接入全部 8 处单根/多根/切片 `State` 纪元回收点，`SCRUB=1` 时 `0xDD` 清洗 `used_list`/`free_list`，`NOCACHE=1` 时强制 `.free_all`，`.fast`/`.small` 编译期零指令

## 主控串行验收清单（`BT-4`）

- [x] 串行编译并运行 `packages/compiler`、`packages/cli`、`test-arena`、`test-rt-debug`、`test-standard-json`、`test-standard-csv`、`test-standard-bytes-scan`、`test-standard-compress`、`test-standard-regex`、`test-store-reclamation`（含 `ZXC_RT_SCRUB=1/true` / `NOCACHE=1/true` / `GUARD=1` 实测、保护页越界信号崩溃与 `ReleaseFast`/`ReleaseSmall` 零引用校验，并按 `2026-12-23 07:06` 健康诊断对齐 `rt_debug_flags.zx` `& 0x7f`/`val[0] != 0 && val[0] != '0'`/`.acquire`/`.release` 与移除 `arena_debug_hooks.zig` 多余自检）
- [x] 通过 `pnpm run test:rules`、`pnpm run format:check`、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`，勾选 `[x] BT-4` 并提交推送
