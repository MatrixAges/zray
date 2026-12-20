# Wave 536: `FS-2c` C-ABI Export Declarations (`export extern "c"`) + `alias_borrowed` Perf Fix

结论：**PASS** — 端到端实现 `FS-2c`（`export extern "c" fn/function`、`extern "c"` `struct`/`enum`、`S3` `ref` 边界与传递错误不可逃逸校验），并修复 `alias_borrowed.zx` 全表扫描；三阶段不动点 `stage1 == stage2 == stage3` 逐字节一致，已晋升 `w536-stage3`。

- **指标**：`stage0=w536-stage3` (`12.80 MB`, `13,422,032 B`, `+48.4 KB` vs `w535-stage3`, 余 `0.20 MB` / `13.00 MB`) · SHA-256 `e3353491ff814696810028869054d7aff324e6bf6db297c4d32de203bedca62d` · 稳态 `smoke_stage1.py` 3 轮 `11.42s/418MB`、`11.41s/420MB`、`11.44s/418MB`（首跑冷抖动 `12.52s`）· `unref=0` (`manifests=7, all=13395, reachable=13863, exports=11374`) · `REPO_RULES=PASS` · `format.mjs --check` PASS · `AUDIT=PASS` (`--diagnosis-gate`, `SEED_NET=+0`)
- **验证**：`test-fs2c` 9/9（含 0/1/多参链接符号、`extern struct` 偏移序、`enum(c_int)`、`try` 错误映射、纯 C-ABI 模块、共存默认导出、`S3` `ref` 与全部 10 类负向拒绝）· `test-fs2b` / `test-ergonomics` / `test-ownership-contracts` / `test-toolchain` (8/8) · `test-standard-resources` (`ReleaseSmall -j1`, HTTP 70/70, stdio 50/50) · `compiler` (`test ReleaseSmall`) / `pkgs` (`ReleaseSmall`) / `cli` (`install test ReleaseSafe -j2`) 全绿。
- **核心改动**：
    - `core` + `frontend` + `lint`：新增 `ir.ExportConvention`/`CExport`/`Program.c_exports`、`c_abi_label_prefix = "extern:c:"` 及 `Kind.Object` 标签白名单；上下文感知解析 `export extern "c" type/enum/fn/function`（免默认导出模块、禁 payload enum/generator/`throws`），同步 `ast_lower` 合成声明与 `lint` 顺序规则。
    - 语义 + 分析 + IR 校验：按声明序保留 `extern:c:` `Kind.Object` 字段并阻止与普通对象合并（对象字面量重排与展开保序），新增 `c_abi_type.zx` 与传递错误不可逃逸检查；修复 `publication/entry/finish.rx` 丢失无默认导出模块私有函数表问题；紧凑校验 `ir/validate.zig` 中 `c_exports`。
    - `genz` + 测试：新增 `ExpressionsKind.ExternStructType` / `Token.ExternStructOpen` 与 `enum(c_int)` 发射，零模板/零 `RawCode` 且不膨胀 `generated_execution_genz_facade`；以紧凑 `c_abi_exports.zig`（`emitted_alloc` 归 `self.allocator`）生成 `pub export fn ... callconv(.c)`；`alias_borrowed.zx` 移除 O(N_types) 全表扫描；新增 `fs2c_cabi_export_test.zig` (`test-fs2c`)。
- **Plan**：[plan-536.md](../plans/plan-536.md)
- **Diff**：93 tracked modified + 4 new (`c_abi_type.zx`, `c_abi_exports.zig`, `fs2c_cabi_export_test.zig`, `plan-536.md`) + `wave-536.md`；`todos_self_hosted.md` 勾选 `FS-2c` `[x]`。
