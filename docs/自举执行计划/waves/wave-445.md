# Wave 445: GW-6a 纯 Zig 后量子密码底座（ML-KEM / ML-DSA / AEGIS-256）

**结论**：基于 Zig 0.17.1 内置 `std.crypto` 完成零外部 C 依赖的后量子密码底座 `GW-6a`，提供混合抗量子密钥协商（`X25519 + ML-KEM-768/1024` 与标准 TLS `X25519MLKEM768`）、抗量子身份签名（`ML-DSA-65/87`）及就地零拷贝 256-bit AEAD（`AEGIS-256` / `AES-256-GCM` + 防重放滑动窗 + 前向保密 `rekey`），并通过全套单测与四目标交叉编译。

- **实测性能（macOS ARM64 ReleaseFast）**：`X25519+ML-KEM-768` 全套握手（keygen+encaps+decaps）`164.7 us/op`，`X25519+ML-KEM-1024` `197.0 us/op`；`ML-DSA-65` 签名 `145.0 us/op` / 验签 `22.3 us/op`；16 KiB 就地加解密往返吞吐 `AEGIS-256` `10,954.9 MB/s`、`AES-256-GCM` `2,668.7 MB/s`。
- **验证门禁**：`test-gateway-reactor` `23/23`（`1s`, `MaxRSS 4 MB`）、`native_reactor` 本地 `7/7`（`451 ms`）及四目标交叉编译（`aarch64-macos` / `x86_64-linux-gnu` / `aarch64-linux-gnu` / `x86_64-windows-gnu`）4/4 通过；`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`（`REV 0` 越界）。

## 核心改动

- **Pure-Zig 后量子密码原语（`packages/std/src/gateway/pqc.zig`、`packages/std/src/gateway/root.zig`）**：封装 `HybridKem`（`X25519MlKem768`/`X25519MlKem1024`）、`TlsX25519MlKem768`（IANA `0x11EC` 原始拼接共享密钥 64B）、`IdentitySigner`（`MlDsa65`/`MlDsa87` 带域隔离与对冲抗故障随机噪声）、`SessionKeys`（HKDF-SHA256 双向密钥派生、`AEGIS-256`/`AES-256-GCM` 就地 zero-copy `sealInPlace`/`openInPlace`、64 包乱序防重放滑动窗、`rekey` 纪元棘轮、密钥擦除 `zeroize`）及 `OptionalSession(.none)` 编译期 0 字节门控。
- **单测与跨平台验证（`packages/test/tests/standard/gateway/pqc_test.zig`、`skills/http-gateway-benchmark/native_reactor/src/gateway_test.zig`）**：覆盖随机与确定性 KEM/签名往返、IND-CCA2 密文篡改隐式拒绝、空/非对齐/64 KiB 就地加解密、Aegis/GCM 鉴权失败擦除明文缓冲、乱序滑动窗边界、纪元 `rekey` 密文隔离与零体积编译期门控断言。
