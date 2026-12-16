# Wave 439: GW-5a RFC 6455 WebSocket 适配器与 Gateway 接入

**结论**：完成 `GW-5a`——在同一 `Reactor(comptime Handler)` 上落地 RFC 6455 全双工 WebSocket 协议适配器并与 `<Gateway protocol="websocket">` 全链路接通；`smoke` 9.23s 通过、`test-gateway-reactor 9/9`、编译态 `Gateway applications 94/94`、四端交叉编译及万级长连接实测 `10,000` 并发 `0.50s`（`165.02 MB` RSS）全绿。

- **Smoke & Rules**：`smoke_stage1` `bin=12.74 MB`, `wall=9.23s`, `max_rss=333 MB`；`test:rules 45/45`, `REPO_RULES=PASS`, `AUDIT=PASS`
- **Tests & Stress**：`test-gateway-reactor 9/9`（`422 ms`, `MaxRSS 4 MB`, 含 128 并发回环零泄漏）；`test-gateway 94/94`（`74/74 steps` 编译并跑通 `<Gateway protocol="websocket">` 64 KB/分片/Ping-Pong/共享 `<State>`）；`serveWebSocket` 四端交叉编译通过（macOS `432 KB` / Win64 `1,004 KB` / Linux x64/ARM64）；本地 `10,000` 并发 WebSocket 连接与回显 `0.50s` `0` 错误、`165.02 MB` RSS

## 核心改动

- **万级连接池容量扩展（`packages/std/src/gateway/{pool,backend_windows}.zig`）**：将 `MAX_CHUNKS` 由 `16` 扩至 `64`（单 worker `4096` 槽、惰性按需分块），Windows RIO CQ 容量相应扩至 `8192`。
- **RFC 6455 编解码与处理器（`packages/std/src/gateway/{ws_codec,websocket,http1,root}.zig`）**：新增 `101` Upgrade 校验、SHA-1/Base64 握手摘要、7/16/64 位帧头与 32 位原地掩码解码；`WebSocketHandler` 完整支持大帧（兼容固定/动态缓冲）、分片重组、交错 `Ping`/`Pong`/`Close` 与无掩码 `1002`/超限 `1009` 错误关闭，并在 `root.zig` 暴露 `comptime protocol` 零开销静态分发及 `serveWebSocket`。
- **编译器与代码生成接入（`packages/compiler/`、`packages/cli/`、`packages/genz/src/analysis/gateway/`）**：`routes/analyze.rx` 放行 `protocol="websocket"`，经 `Gateway.Options` / `workflow` / `entry` / `prelude` 穿透 `protocol` 常量并在 `host/serve.zx` 调用 `gateway.serve` 完成静态分发。
- **单测、推断与端到端回归（`packages/test/tests/{standard,rx/inference,runtime}/gateway/`）**：新增 `websocket_test.zig`（RFC 向量与回环测试）、`ws.gateway.rx` + `websocket.ts` E2E 用例并切换 `validation.zig` 放行 `websocket` 协议校验。
