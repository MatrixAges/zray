# Plan 602 — `CZ-2` 收口、`CZ-3` 结构化 AST 化简与 `DX-45` 第 2–3 项构建/烟测加固

- **前置基线**：提交 `d19ed21c5`（Plan 601），`stage0` = `.zig-cache/verification-tmp/w601-stage3/bin/zxc-bootstrap`（`16.32 MB`）；`main` 生成 `.zig` 基线 `7,321` 文件 / `40.72 MB`、`@as(` `190,840`、`block_N:` `133,407`、`const operand_/value_/index_` `290,535`、`ebN:` `11,640`；空闲 `smoke_stage1.py` `10.76s / 10.81s`。
- **目标**：独立性能与代码质量/验证卫生里程碑（零新语法，不混入删 Zig 迁移），清零 `ebN`、大幅消减 `@as(`（`>= 60%`）、`block_N:`（`>= 65%`）与单次临时绑定，并补齐 `smoke_stage1.py` `ast-check` / `signatures.zig` 断言与 `-Dgenerated-partitions=0` 每子包 `zxc_standard` 绑定（`DX-45` 2–3 项）。

## 并发执行轨道（严格互斥 `--owns`，禁止子代理跑 `zig build`）

- [x] **Track 1 (`w602-t1-builder-zx-err`)** — `--owns packages/genz/src/ast/builder packages/genz/src/analysis/types/definitions/build.rx`：新增结构化 `err_helper.zx` 在所有生成包 `zx` 命名空间统一注入 `pub inline fn errReturn(e: anytype) @TypeOf(e)`，扩展 `BundleInput` 传递 `statement_base` / `field_base` 保持单模块偏移一致（`CZ-2` 共享错误返回辅助）。
- [x] **Track 2 (`w602-t2-printer-cz2-cz3`)** — `--owns packages/genz/src/printer`：在打印器切换 `zx_abi.zx.errReturn(...)`/`zx.errReturn(...)`（含 `slices/indices/ranges` 全声明模式识别，清零全部 `11,640` 处 `ebN:`）、落地目标类型驱动 `@as(...)` 与 `.{...}` 消减（`190,840 -> 67,888`，`-64.4%`）、并实施零拷贝结构化 AST 化简（单句 `break` 块与 `.@"0"` 空二元组解包、4 类与字段投影 `block_N` 拍平、跨作用域单次临时绑定与不可变别名内联；`block_N:` `-65.5%`，`tmp_const` `-34.7%`）。
- [x] **Track 3 (`w602-t3-dx45-hygiene`)** — `--owns scripts/smoke_stage1.py packages/compiler/build`：在 `scripts/smoke_stage1.py` 计时结束后增加 `signatures.zig` `zx_abi` 导入校验与 `zig ast-check` 34 文件抽检（`--skip-ast-check` 可选），并在 `packages/compiler/build/{parser.zig,zig}` 为 `main`/`execution`/`io` 分别绑定各自 `zxc_abi` 对应的 `zxc_standard` 并保持 `generated_standard` 面向 CLI/测试兼容（`DX-45` 2–3 项）。

## 主控串行验收与收口清单

- [x] 完成 `w602-stage1` 构建（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）与 `smoke_stage1.py`（墙钟/RSS/`ast-check`）。
- [x] 实测 `main` 生成 `.zig` 中 `ebN=0`、`@as=-64.4%`、`block_N=-65.5%`、`tmp_const=-34.7%`、总体积 `32.47 MB`，并验证 `-Dgenerated-partitions=0` 编译通过（`w602-p0` 3m34s）。
- [x] 完成 `w602-stage2` / `w602-stage3` 三阶段逐字节一致性对比（`SHA-256 89bcceadac734fbd26a3d2228eaaa70536500eb8eb5f48e6f3bc1c2e2c8ff57f`，`16.51 MB`）。
- [x] 完成 `packages/cli`、`packages/pkgs` 与 `packages/test` 16 项全套测试（含补充 `CZ-2`/`CZ-3` 3 项单测与 `pipeline_test` 更新），并完成 2 轮严格空闲 `smoke_stage1.py` 测速（`10.53s / 10.55s`、`623 / 615MB`）。
- [x] 清理临时构建目录并更新 `.zig-cache/.cleanup-keep`、完成工程规范与静态审计，更新任务文档后全量提交推送。
