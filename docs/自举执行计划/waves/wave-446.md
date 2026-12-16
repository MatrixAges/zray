# Wave 446: GW-6b 协议无关上层端到端量子加密信封（ProtocolOverlay）

**结论**：完成 `[x] GW-6b`——实现纯 Zig 协议无关量子加密信封 `ProtocolOverlay` 与客户端状态机 `PqcClient`，在统一 `Http1Config` 调度契约下无侵入适配全 8 种 Gateway 协议（`http`/`websocket`/`tcp`/`mqtt`/`grpc`/`udp`/`kcp`/`quic`），支持 `X25519+ML-KEM-768/1024` 握手、`ML-DSA-65/87` 服务端签名锁定、256-bit `AEGIS-256`/`AES-256-GCM` 密文路由、防重放拦截、明文降级 `426` 拒绝及会话内对称与 PQ-KEM 双模式 `REKEY`。

- **本地与 E2E 测试**：`test-gateway-reactor 25/25`（`976 ms`, `MaxRSS 11 MB`，覆盖真实环回 `HTTP/1.1`、`TCP` 与 `UDP` 端口上的 PQC 握手、双向加密、在线 `REKEY` 与防重放）；`native_reactor 7/7`（`463 ms`, `MaxRSS 12 MB`）。
- **交叉编译与门禁**：`aarch64-macos` / `x86_64-linux-gnu` / `aarch64-linux-gnu` / `x86_64-windows-gnu` 四目标交叉编译 4/4 通过，`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`（`REV 0` 越界）。

## 核心改动

- **协议无关量子加密信封（`packages/std/src/gateway/pqc_overlay.zig`、`packages/std/src/gateway/root.zig`）**：定义二进制信封格式 `"ZPQE"`（`CLIENT_HELLO`/`SERVER_HELLO`/`DATA`/`REKEY_REQ`/`REKEY_ACK`/`ALERT`）、16 分片无锁化线程安全会话表、解码→无锁分发→加密三段式调度与内部路由还原（`splitRoutePayload`），暴露零开销编译期开关 `serveWithOverlay`。
- **多协议环回 E2E 测试（`packages/test/tests/standard/gateway/pqc_overlay_test.zig`、`skills/http-gateway-benchmark/native_reactor/src/gateway_test.zig`）**：验证双套件握手与签名防篡改、双模式 `REKEY`（对称棘轮 + 混合 PQ-KEM 后向保密）及 `HTTP`/`TCP`/`UDP` 实时套接字加密往返。
