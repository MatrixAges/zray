# Wave 459: CB-2d 试点 3 — `DenseBitSet` 接入核心与编译器内部可达/访问掩码

**结论**：完成 `[x] CB-2d`：保留纯 ZX `genz` 唯一性代码与跨 ZX ABI `[]bool` 切片不变，为 `packages/simd` `DenseBitSet` 补齐 `setAssumeCapacity` 与跨 64-bit 字边界单测，并将 `core/native_references` 及编译器 `rx/analysis/project`、`source_graph`、`backends/zig/modules` 共 5 处 Zig 内部布尔标记数组迁至 `DenseBitSet`（缩减可达/DFS/BFS 状态内存 ~8x）；`6` 份核心清单输出与 `w454-stage3` 逐字节完全一致，`[ownership-audit] total=0` 与全量回归全绿。

- **Smoke**: `bin=12.79 MB`, `wall=9.92s`, `max_rss=333MB`（`w459-stage1` 自 `w454-stage3` 编出；`infer=2707ms` 较 `2758ms` 继续降 `-51ms`，`max_rss` 从 `334MB` 微降至 `333MB`，`STAGE1_SMOKE=PASS`）
- **Parity**: `compiler/{main,execution,host,io}.json` 与 `cli/{main,execution}.json` 共 `6` 份清单由 `w454-stage3` 与 `w459-stage1` 独立对比（排除 `.zxc-inputs` 编译器版本指纹），生成物与 `.zxc-files` 逐字节完全一致（`PARITY_EXACT=PASS`）且全部清单 `[ownership-audit] total=0`
- **Verify**: `packages/simd` `Debug`/`ReleaseSafe`、`packages/compiler test-rx`、`packages/cli` 构建、`packages/test`（`test-arena`, `test-loop-string-copy`, `test-standard-cli`, `test-rx-cli`：`test-rx-cli` 16/16 + 11 CLI scenarios + 33 RX runtime/State/Dispatch tests 等 0 fail）、`pnpm run test:rules 49/49`、`REPO_RULES=PASS`、`AUDIT=PASS`

## 核心改动

- **`DenseBitSet` 快路径（`packages/simd/src/bitset.zig`, `packages/simd/tests/bitset_test.zig`）**：新增无边界分支 `setAssumeCapacity(bit)` 并在 SIMD/标量双重实现下补齐跨 `0/63/64/127/128/255` 字边界单元测试。
- **核心与编译器可达/状态掩码迁移（`packages/core/src/native_references.zig`, `packages/compiler/src/rx/analysis/project.zig`, `packages/compiler/src/rx/analysis/project/source_graph.zig`, `packages/compiler/src/backends/zig/modules.zig`）**：将 `contains` 类型依赖标记、`reachable` 模块闭包、`AppStateResolver.visiting`、`Construction` BFS `seen` 与 `Sources` `upgrading` 状态数组全部切换为 `DenseBitSet`。
- **Diff**: 6 modified（`+69/-46`，生产 Zig `+49/-46` `NET=+3`，`MAX_SINGLE=+7 <= 50`），零 `@ptrCast`、零源码内联 `test`、零 `--serve` 或 worktree 残留。
