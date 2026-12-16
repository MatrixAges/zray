# Wave 440: GW-5b TCP 零拷贝二进制流适配器与 Gateway 接入

**结论**：完成 `GW-5b`——在同一 `Reactor(comptime Handler)` 上落地 `tcp` 零拷贝流适配器（`raw` / 4B 大端 `length_prefixed_u32` / 自定义定界符及写背压限流）并接通 `<Gateway protocol="tcp">`；`smoke`、`test-gateway-reactor 12/12`、编译态 `Gateway applications 96/96`、四端交叉编译与规则/审计门禁全绿。

- **Smoke & Rules**：`smoke_stage1` 通过，`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`（`PROD_ZIG +427`、`REV 0` 越界）
- **Tests & Cross-Compile**：`test-gateway-reactor 12/12`（`594 ms`, `MaxRSS 4 MB`, 含 `raw` 64 KB、16 路管线、1B 分片、`dyn_read` 64 KB、超限断连、换行定界与 64 并发零泄漏）；`test-gateway 96/96`（`74/74 steps` 验证 `tcp.gateway.rx` 并行状态共享与大帧断连）；`serveTcp` 四端交叉编译通过（macOS `398 KB` / Linux x64 `4,158 KB` / ARM64 `4,033 KB` / Win64 `978 KB`）

## 核心改动

- **TCP 流反应器与原生适配器（`packages/std/src/gateway/{tcp,http1,root}.zig`）**：新增 `TcpHandler`、`serveTcp`、`TcpResponse`（`sendRaw` / `sendLengthPrefixed` / `sendDelimited`）及 `serveHttpAdapter`（`WireMode.tcp_framed` 4B 长度前缀、`/path\n<body>` 路由提取与 `max_write_backlog_bytes` 慢连接背压），`root.zig` `comptime serve` 注册 `"tcp"` 分支。
- **编译器路由放行与全链路测试（`packages/compiler/src/rx/analysis/gateway/routes/analyze.rx`、`packages/test/`）**：在 `analyze.rx` 以嵌套双条件放行 `"tcp"`，更新 `validation.zig`，新增 `tcp_test.zig` 与编译态 `tcp.gateway.rx` + `tcp.ts` E2E 用例。
