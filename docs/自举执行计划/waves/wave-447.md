# Wave 447: GW-6c 传输层混合 PQC TLS 1.3 与 `<Gateway security=...>` 集成

**结论**：完成 `[x] GW-6c` 实现与本地全门禁验收（提交 `5f2ea1d1e`、`fe3fe6b05`）：落地纯 Zig RFC 8446 混合 PQC TLS 1.3 传输、编译器/CLI/代码生成器声明式 `security="none|pqc_envelope|tls_pqc_hybrid"` 全链路透传与编译型 E2E / 跨平台 `--pqc-bench`；前序 `3cc022f6c` 已过 GitHub Actions 4/4（run `49703579987`），`5f2ea1d1e`/`fe3fe6b05` 触发 CI 时遇到平台侧 0 秒 `startup_failure`（0 jobs，workflow 未改），暂记为外部阻断待 CI 恢复后补跑四端测试与 Benchmark。

- **实测验证**：`test-gateway-reactor 27/27`（`1s`, `11 MB`）；`packages/compiler` `test-rx 37/37`（`377 ms`）；`packages/test` `test-gateway` `74/74` 步 / `105/105` E2E 检查全过；`native_reactor` `gateway_test 8/8`、`test_reactor.py` 全协议 + 实时 `pqc_envelope`/`tls_pqc_hybrid` + `--pqc-bench`（`kem768=221.7 us`, `kem1024=169.1 us`, `mldsa65 sign=141.9 us` / `verify=21.6 us`, `AEGIS-256 11,824.7 MB/s`, `AES-256-GCM 3,042.1 MB/s`）；四目标交叉编译 4/4 PASS；`smoke_stage1.py` PASS（`10.53s`, `333 MB`, `12.74 MB`）；`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## 核心改动

- **纯 Zig 混合 PQC TLS 1.3（`packages/std/src/gateway/tls_pqc.zig`、`packages/std/src/gateway/root.zig`）**：实现 RFC 8446 `X25519MLKEM768`（`0x11EC`）+ `ML-DSA-65` `CertificateVerify` + `AEGIS-256-SHA512`/`AES-256-GCM-SHA384` 记录层、`KeyUpdate` 棘轮、`TlsPqcHandler`/`serveTlsHttp` 及编译器静态分发入口 `serveSecured`。
- **编译器/CLI/代码生成透传与测试（`compiler/src/rx/`、`backends/zig/`、`cli/src/cli/rx/`、`genz/src/analysis/gateway/`、`packages/test/`、`skills/http-gateway-benchmark/`）**：在 `GatewaySchema` 新增 `security` 枚举与校验并经 `entry`/`prelude`/`host` 生成 `serveSecured` 调用；补齐 `tls_pqc_test.zig`、编译型 `pqc_envelope`/`tls_pqc_hybrid` E2E fixture 与 `--security`/`--pqc-bench`。
