# Wave 441: GW-5c MQTT 3.1.1 / 5.0 反应器与 Gateway 接入

**结论**：完成 `GW-5c`——在同一 `Reactor(comptime Handler)` 上落地 MQTT 3.1.1/5.0 编解码器、零堆分配连接状态机与 `<Gateway protocol="mqtt">`；`smoke`、`test-gateway-reactor`、`test-gateway 98/98`、四端交叉编译、万级并发 IoT 长连接心跳压测与规则/审计门禁全绿。

- **Smoke & Rules**：`smoke_stage1` 通过（`9.17s`, `MaxRSS 331 MB`, `12.74 MB`），`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`（`PROD_ZIG +1,319`, `REV 0` 越界）
- **Tests & Stress**：`test-gateway-reactor` 全绿（含 varint/通配符单测、3.1.1 `SUBSCRIBE`/`PING`/QoS 0&1/64 KB `PUBLISH`/`UNSUBSCRIBE`、5.0 `Properties` 与 `Response Topic` 路由、协议违例断连）；`test-gateway 98/98`（`74/74 steps` 验证 `mqtt.gateway.rx` 3.1.1/5.0 路由与跨会话 `<State>`）；`serveMqtt` 四端交叉编译全通过（`aarch64-macos` / `x86_64-linux-gnu` / `aarch64-linux-gnu` / `x86_64-windows-gnu`）；10,000 并发 IoT 连接 `CONNECT`+`PINGREQ` 全通过（`518 ms`, `Peak RSS 166.70 MB`, ~16.7 KB/连接, 0 错）

## 核心改动

- **MQTT 3.1.1/5.0 编解码与处理器（`packages/std/src/gateway/{mqtt_codec,mqtt,http1,root}.zig`）**：新增变长整数、UTF-8/通配符（`+`/`#`/`$SYS`）主题匹配、3.1.1 与 5.0 `Properties`（含 `Response Topic` 提取）零拷贝解析与零分配应答编码；`MqttHandler` 每连接仅增 ~80 B 状态并复用 `dyn_read` 承接超大包，在 `http1.zig` 新增 `WireMode.mqtt_publish`（`queueMqttPublish`），在 `root.zig` `serve` 注册 `"mqtt"` 分支。
- **编译器放行与端到端验证（`packages/compiler/src/rx/analysis/gateway/routes/analyze.rx`、`packages/test/`）**：在 `analyze.rx` 放行 `"mqtt"`，更新 `validation.zig`，新增 `mqtt_test.zig` 与编译态 `mqtt.gateway.rx` + `mqtt.ts`（3.1.1/5.0 E2E 与 `<State>` 共享）。
