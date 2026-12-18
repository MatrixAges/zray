# Wave 515：纯 ZX 64 字节 Compaction SIMD 词法器接入编译器前端（`ST-7` 完成）

**结论**：对照 [plan-515.md](../plans/plan-515.md) 将 64 字节 `@ctz` 位图压缩词法器与 64B `lookup4` SIMD UTF-8 校验以纯 ZX 完整接入 `compiler` 前端并删除旧字节状态机，对齐全套差异测试与编译器单测，隔离实测 **`1.661 GB/s`** 达同机原生 Zig SIMD（`1.618 GB/s`）的 **102.67%**（较标量提速 **2.19x**），正式完成 `ST-7`。

- **Stage0 & Smoke**：沿用 `w500-stage3`（`12.20 MB`）；新构建 `w515-stage1` 隔离冒烟通过（`wall=11.43s`，`max_rss=323MB`，`bin=12.51MB`，`STAGE1_SMOKE=PASS`）。
- **Verify**：`packages/cli` 构建、`packages/compiler` 单测、`test-compaction-lexer`（9/9 差异对拍）/ `test-literals-patterns` / `test-simd-vectors`、`format:zray:check`、`test:rules`（55/55）、`REPO_RULES=PASS` 与 `AUDIT=PASS` 全绿。
- **Benchmarks（隔离实测）**：1,087,910 B 真实 `.zx` 语料（199,081 token，校验 `0xa671c5b0b109d390` 一致）上 `zray_lex` 达 **`1.661 GB/s`**（best `1.674 GB/s`，`654.84 us`），超越 `zsimd_lex` **`1.618 GB/s`**（`102.67%`）与 `scalar_lex` **`0.758 GB/s`**（`2.19x`）。
- **Hotpath**：在 `scan_tokens.zx` 主循环内联 4x `simd.loadVec16` 命中 `genz` `unchecked_load16`，将 `matchShort` 单次长度守卫收紧至可自动内联、消除 `matchKeywordSpan` 越界错误路径、直接内联双字符运算符分派，并将 `std:simd` / `std:bytes` 边界改为循环不变形式。
- **Diff**：新增 `lexer/compaction/{classify,scan_tokens,scan_tail,scan_special,scan_string,scan_comment,scan_literal,scan_template,scan_ident_tail}.zx` 与 `packages/test/{build/compaction_lexer.zig,tests/lexer/*}`，简化 `utf8/validate.zx` / `match_keyword*.zx` / `scan.zx` 并删去 `lexer/{bytes,skip,publish}.zx` 与 `utf8/{step,model}.zx`；勾选 `[x] ST-7` 并转入 `ST-8`。
