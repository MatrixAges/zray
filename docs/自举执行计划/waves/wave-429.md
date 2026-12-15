# Wave 429 (`S5c`: Gateway `useRequest` / `useSignal` / `useDeadline` 与超时/取消透传)

**结论**：完成 `S5c` 并收官 `[x] S5`——在 `std:http`/`std:process`/`std:time` 补齐 `useRequest()` / `useSignal()` / `useDeadline()` 动态能力、以 `std.Io` 零复制代理包装无 TLS 透传至 `<Parallel>`/`http.request`/`clock.sleepMs`/Gateway 与 CLI 退出信号，并在 Gateway Schema/Codegen 接通 `<Gateway timeout_ms>` / `<Route timeout_ms>`、断连感知及 `504` 超时响应。

- **Stage1 & Verify**：`w429-stage1`（`-Doptimize=ReleaseSmall`）`bin=12.80 MB` (`13,423,424 B <= 13,631,488 B`)，`Segment __TEXT=13,209,973 B < 13,418,496 B`；空闲 `smoke_stage1.py` `wall=9.45s max_rss=335MB bin=12.80MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；`test-state` `119/119`（含 `request_hooks_test`）、`test-state-runtime` `33/33`（含 `S5c` Gateway & CLI E2E）、`test-gateway` `9/9 + 90/90`、`test-rx-state-app` `8/8`、`test-standard-resources` `268/268`、`test:rules` `44/44`；`verify_tier1.py` `12/12 PASS`（`264.4s`）、`format:check` `exit=0`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## 核心改动

1. **标准库请求上下文与取消/截止时间运行时（`packages/std/interfaces/{http,process,time}.d.zx`、`packages/std/src/{request_context,http/root,http/transport,process,time}.zig`）**：新增 `useRequest` / `useSignal` / `useDeadline` 及 `Request`/`Signal`/`Deadline` 能力声明；通过 `request_context.Scope`（全 106 项 `std.Io.VTable` 代理转发、跨连接清理、POSIX 非阻塞 `poll`+`MSG.PEEK` 检测 EOF 取消与外部 `SIGINT`/`SIGTERM` 异步安全标记）将请求元信息、共享原子取消状态与 `deadline_ns` 自动透传给 `clock.sleepMs`、`http.request` 及 `<Parallel>`/`useEffect`/`createListener`。
2. **Gateway `<Gateway timeout_ms>` / `<Route timeout_ms>` 与请求上下文注入（`packages/compiler/src/{rx,backends/zig}`、`packages/genz/src/analysis/gateway/`）**：为 Gateway 与 Route 增加表达型 `timeout_ms` 配置与行级继承覆盖；在 `host/dispatch.zx` → `dispatch/` → `invoke/input/req_context.zx`（`read_body` 之前保留 `head`）自动创建 `Scope` 并将 `req_io` 传入服务入口，`error.Timeout` 统一响应 `504 gateway_timeout`，并在 `validate_cap_provider.zx` 放行 `request`/`signal`/`deadline` `<Provider>` 静态单态化。
3. **单测、E2E 与状态清单收口（`packages/test/tests/standard/resources/time_test.zig`、`packages/test/tests/state/{request_hooks_test.zig,runtime_e2e_test.ts}`、`docs/todos_self_hosted.md`）**：覆盖 `request_context` 单测、`useRequest`/`useSignal`/`useDeadline` 正反契约/路由属性/Provider 测试、Gateway `504`+出站截断+断连取消及 CLI `SIGTERM` 优雅退出 E2E，并将 `todos_self_hosted.md` `S5` 标记为 `[x]`。

- **Diff**：`PROD_ZIG +534 -40 NET=+494 (SEED_NET=+0)`，`EFF_RX_ZX +249 (eff +296/-47, raw +416/-54 net +362, new_files=1)`。
