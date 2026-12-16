# Wave 444: GW-5 全 8 协议跨平台修复与 GitHub Actions 四端验收收口

**结论**：完成 `[x] GW-5`——对齐 `UdpReactor` 三端 `backend_mode`/`ready_cb`、Linux `mmsghdr` 与 Windows RIO/WSA 边界，将 `native_reactor` 与 `test_reactor.py` 扩展至全 8 协议（HTTP/WebSocket/TCP/MQTT/gRPC/UDP/KCP/QUIC）并跨平台编译通过后，一次性在 GitHub Actions（run `49700342005`）**4/4 全部通过**，正式勾选 `[x] GW-5`。

- **CI 4/4（run `49700342005` on `8fe646329`）**：`linux-x64`（`io_uring` + `epoll`）、`linux-arm64`（`io_uring` + `epoll`）、`windows-x64`（`RIO` `RIOReceiveEx`/`RIOSendEx` over `IOCP` + `IOCP` 兜底）与 `macos-arm64`（`kqueue`）四平台全 8 协议测试 **4/4 PASS**
- **Local & Rules**：四目标交叉编译（`aarch64-macos` / `x86_64-linux-gnu` / `aarch64-linux-gnu` / `x86_64-windows-gnu`）4/4 通过；`test-gateway-reactor 20/20`（`807 ms`, `MaxRSS 4 MB`）、`test_reactor.py` 全 8 协议通过、`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`（`PROD_ZIG +26`, `REV 0` 越界）

## 核心改动

- **三端 UDP 反应器与 RIO/Linux 跨平台修复（`packages/std/src/gateway/udp_reactor.zig`）**：对齐 `listen_cfg.backend_mode` 与 `ctrl.setPort` / `ready_cb` 后端名，修正 Linux `mmsghdr`（`.hdr`/`.len`）、Windows `WSAStartup`/`.FALSE`/RIO 先关后注销顺序与 `128` 槽发送环。
- **全协议跨平台 CI 套件扩展（`skills/http-gateway-benchmark/`、`.github/workflows/gateway-test.yml`）**：为 `zray_reactor` 新增 `--protocol` 静态分发并允许 `.POST` 调用 `/plaintext` 与 `/json`，新增 `protocol_checks.py` 并集成至 `test_reactor.py`。
