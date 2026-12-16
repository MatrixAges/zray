# Wave 453: CB-1b bootstrap-stage 接入 Apple ld 系统链接器

**结论**：完成 `[x] CB-1b`：在 macOS 原生分区构建中将 `packages/compiler` 的 `bootstrap-stage` 从 Zig Mach-O 链接器切换至系统 Apple `ld`（`/usr/bin/xcrun clang -Wl,-reproducible`），保留非 macOS / 交叉 / 非分区回退路径；完成三阶段逐字节不动点与全套编译器、CLI 及测试回归验证并晋升新 `stage0`。

- **Smoke**: `bin=12.92 MB`, `wall=9.60s`, `max_rss=334MB`（`w453-stage3`，`13,547,648 B`，`stage2 == stage3` SHA-256 `84abbaf2129817ec8ff196ade38ec0744ee5958d51236dbd62756ac1cb57f6aa`）
- **Boot**: `boot_cold=113.15s / 1,132.1 MiB`（`N=4`, `ReleaseSmall`, 较 Zig Mach-O `113.04s / 1,130.5 MiB` 持平，确定性通过 `-Wl,-reproducible` 闭环）
- **Verify**: `packages/compiler` `test-rx`、`packages/cli` 构建、`packages/test`（`test-semantic-lint`, `test-standard-cli`, `test-rx-cli`, `test-ergonomics`，`194/194` 用例含 `test-state-runtime` `33/33`）、`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`

## 核心改动

- **平台链接器支持（`packages/compiler/build/system_link.zig`, `compiler_rt.zig`）**：新增 `available`/`link` 调用 `/usr/bin/xcrun clang`（配置 `-Wl,-stack_size,0x1000000`、`dead_strip` 与 `-Wl,-reproducible`）；`compiler_rt.zig` 拆分 `buildObject(b, root)` 产出独立 `compiler_rt` 目标文件供静态归档宿主链接。
- **分区 `bootstrap-stage` 接线与传递符号保留（`packages/compiler/build.zig`）**：可用时将 `root` 编为静态库并串联分区的 `.o`/`.a` 文件经 `system_link.link` 产出 `zxc-bootstrap`；无条件保留 `root.addImport("zxc_generated_objects", objects)`，确保下游 `test-state-runtime`（如 `ref-host-gen`）通过 `compiler -> parser_modules.io -> generation_host` 正常继承生成符号。
- **Diff**: `packages/compiler/{build.zig,build/compiler_rt.zig,build/system_link.zig}` 共净增 `+109L`，零 ZX/RX 源码改动，零工作区残留。
