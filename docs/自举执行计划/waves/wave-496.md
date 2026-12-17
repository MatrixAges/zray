# Wave 496: `std:json` 与 `std:url` 全量纯 ZX 自举及源码目录压缩按需加载

**结论**：对照 [plan-496.md](../plans/plan-496.md) 端到端完成 `FS-1` 轨 1 `std:json`（RFC 8259 解析、零拷贝字符串切片与格式化）与轨 2 `std:url`（WHATWG 解析、零堆分配 `canParse` 快路径、IPv4/IPv6、Origin、POSIX/Windows File URL 及 Unicode 18.0.0 IDNA/NFC/Punycode 全表）纯 ZX 自举迁移，同步落地 `standard_source_catalog` `flate` 压缩与按需解压，保持阶段产物 `12.97 MB <= 13.00 MB` 并全部定向实测一次全过。

- **Plan & Metrics**: [plan-496.md](../plans/plan-496.md) · `GATE=wave (AUDIT=PASS POW=PASS)` · `PROD_RX_ZX=+5,465 / EFF=+4,008` · `MAX_SINGLE=+43` (`standard_sources.zig`) · `STAGE1_SMOKE=PASS` (`wall=10.88s`, `max_rss=334MB`, `bin=12.97MB`)

## 工作量证明与按模块验证

- **源码目录压缩与按需注入（`M0`）**：`compiler/build/standard.zig` 与 `zx/modules/standard_sources.zig` 将 `"kind": "source"` 标准库打包为单个 raw-deflate 块，未引用时零解压零分配、引用时按传递依赖单次按需注入；通过 `compiler` `zig build test` 及 `test-standard-cli`、`test-standard-url-querystring`。
- **`std:json` 纯 ZX（`M1`）**：新增 13 个纯 ZX 模块实现 RFC 8259 解析（深度 128 边界、`encoding.sliceBytes` 零拷贝、`throw` 有限错误传播与 `tryParse` `OutOfMemory` 透传）及格式化，并将原 Zig 资源测试全数迁入 `packages/test/tests/standard/json/`；`test-standard-json` 双路 8/8 含全部 OOM 注入用例全过。
- **`std:url` 与 Unicode 18.0.0 IDNA 纯 ZX（`M2a`–`M2d`）**：在 `packages/std/src/url/` 落地 104 个纯 ZX 模块（含零堆分配固定宽度 ASCII 十六进制 Unicode 18.0.0 静态表与直调 `std:path/{posix,win32}` 的 File URL），并在 `packages/test/` 通过共享编译桥 `url_zx_impl.zig` 接管 8 套原有资源级一致性套件；`test-url-primitives`、`test-url-punycode`、`test-url-nfc`、`test-url-idna`、`test-url-host`、`test-url-file`、`test-url-parser`（WPT 9 组）、`test-url-api-resources`、`test-url-api`、`test-url-api-library`（6,193 条）与 `test-url-api-native`（6,193 条）全绿。
- **架构清理与合规审计（`M3`–`M4`）**：`packages/std/modules.json` 将 `std:json` 与 `std:url` 转为 `"kind": "source"`，清理 `std/src/root.zig`、`standard_types.zig` 及原有 `interfaces/{json,url}.d.zx` 与手写 `.zig`；`zxc format --check`、`zxc lint` 0 错误、`audit_wave.py --wave-gate`、`REPO_RULES=PASS` 与 `test:rules` 49/49 全过。
