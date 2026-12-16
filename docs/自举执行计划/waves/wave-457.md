# Wave 457: CB-2b 试点 1 — `SimdScanner` 与 NEON 字节扫描接入热路径

**结论**：完成 `[x] CB-2b`：将 `packages/simd` 的 `SimdScanner` 接入 `packages/core/src/utf8.zig`；在保持 `packages/std` 零外部依赖前提下，将 `std/src/bytes/{fast,find}.zig` 与 `bytes.zig` 升级为 16B ARM64 NEON `shrn` 扫描、`findScalar` 与 `has_working_vector_reduce` 标量回退；并将编译器 `rx/syntax/{until,starts,comment,whitespace}.zx` 四处逐字节循环迁至 `std:bytes` SIMD 路径，实测 `main.json` 无回退且全部运行时/文本回归全绿。

- **Smoke**: `bin=12.79 MB`, `wall=9.98s`, `max_rss=334MB`（`w457-stage1` 自 `w454-stage3` 编出；`infer=2715ms` 较 `w454-stage3` `2765ms` 降 `-50ms`，`emit=5811ms`，`write=393ms`，`STAGE1_SMOKE=PASS`）
- **Verify**: `packages/simd` `ReleaseSafe`、`packages/compiler test-rx`、`packages/cli` 构建、`packages/test`（`test-standard-runtime`, `test-rx-text`, `test-standard-cli`, `test-rx-cli`, `test-bytes-index`：67 JS 测例 + 11 RX CLI + Zig 单元全过，0 fail）、`pnpm run test:rules 49/49`、`REPO_RULES=PASS`、`AUDIT=PASS`

## 核心改动

- **`core/utf8.zig` 与 zero-dep `std/src/bytes`（`packages/core/**`, `packages/compiler/build.zig`, `packages/std/src/bytes/**`）**：`core/build.zig(.zon)` 引入 `simd` 模块并在 `compiler/build.zig` 传递，使 `utf8.isValidUtf8` 直接复用 `SimdScanner.isAsciiOnly`；`std/bytes/find.zig` 改用 native 16B/32B 宽度、NEON 4-bit `shrn` 掩码、新增 `findScalar` 及 `has_working_vector_reduce` 标量回退。
- **RX XML 词法/扫描热路径（`packages/compiler/src/rx/syntax/{until,starts,comment,whitespace}.zx`）**：消除 4 处手写单字节 `loop` 改由 `std:bytes` `indexOfScalar`/`startsWithText`/`indexOfText`/`spanAsciiWhitespace` 执行，严格保留双连字符报错与 `\x0b`/`\x0c` 排除语义（净删冗长循环实现）。
- **Diff**: 11 modified（`+177/-184`，净 `-7L`），零新增 `@ptrCast`、零源码内联 `test`、零 `--serve` 或 worktree 残留。
