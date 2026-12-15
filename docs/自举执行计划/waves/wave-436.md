# Wave 436: GW-3a 跨平台协议无关反应器 Reactor 与 RFC 9112 Http1Handler 底座

**结论**：在 `packages/std/src/gateway/` 实现协议无关跨平台事件反应器 `Reactor(comptime Handler)`、动态 64 槽分块连接池与 Worker 可复用临时 Arena，落地 RFC 9112 `Http1Handler` 与两项大包零拷贝优化；`test-gateway-reactor 5/5`（`ReleaseSafe` + `ReleaseSmall` 零泄漏）、`test-gateway 90/90`、四端交叉编译与 Tier 1 `12/12` 全绿。

- **Smoke**: `bin=12.77 MB`（`13,390,576 B`, `Segment __TEXT=13,188,415 B`）, `wall=9.29s`（首测 `9.70s`）, `max_rss=333MB`（`331–336MB`）
- **Verify**: `Tier 1 PASS`（`12/12`, `167.8s`）, `test-gateway-reactor 5/5`（`ReleaseSafe` + `ReleaseSmall` 零泄漏）, `test-gateway 90/90`, 四端交叉编译 PASS（`aarch64-macos` / `x86_64-linux-gnu` / `aarch64-linux-gnu` / `x86_64-windows-gnu`）, `test:rules 44/44`, `REPO_RULES=PASS`, `AUDIT=PASS`

## 核心改动

- **协议无关传输底座（`packages/std/src/gateway/{types,pool,reactor}.zig`）**：提供 IPv4/IPv6/临时端口解析与 `ServerControl` 优雅停机；`ChunkedConnPool`（每块 64 槽、上限 16 块）与 `WorkerScratch`（`retain_with_limit = 512 KB`）；`Reactor(comptime Handler)` 经编译期 OS 静态分派实例化对应后端。
- **三端静态分派后端与双大包优化（`backend_{kqueue,linux,windows}.zig`）**：macOS `kqueue` 与 Linux `epoll` 对 `> 8 KB` 响应直走 `writev` 散列零拷贝写出（Linux `io_uring` 直连非阻塞 2-iov `sendmsg`，仅 `EAGAIN` 时溢写尾部）；Windows `IOCP` + `RIO` 为大响应按需懒注册 8×128 KB 大槽（`0` 小包内存开支）并自动兼容回退标准重叠 `IOCP`。
- **RFC 9112 HTTP/1.1 适配器与单测（`http1_parse.zig`、`http1.zig`、`reactor_test.zig`）**：实现无分配请求头校验与增量 `ChunkedDecoder`，支持 16 路流水线合批、`Expect: 100-continue`、动态大包与输入别名零拷贝隔离；`reactor_test.zig` 覆盖单元与环回实时 TCP 全场景并接入 `test-gateway`。
- **Diff**：全为 `packages/std/src/gateway/` 新增模块、`packages/std/src/root.zig` 导出及 `packages/test/` 测试接线与波次台账，`packages/genz/` 本波未改动（留待 `GW-3b` 接入）。
