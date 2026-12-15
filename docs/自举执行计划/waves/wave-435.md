# Wave 435: GW-2 消除现行 Gateway 5 项热路径瓶颈

**结论**：彻底移除现行 `genz` Gateway 主循环的 5 项系统调用与内存/分块响应瓶颈，将套接字低延迟配置、长连接配额与按上限保留的连接级 Arena 移出热循环，并将全部响应统一至定长 `Content-Length` 直写路径，`test-gateway` `90/90`、`test-state-runtime` `33/33`、四平台交叉编译及 Tier 1 `12/12` 全绿，勾选 `[x] GW-2`。

- **Smoke**: `bin=12.77 MB`（`13,390,576 B`, `Segment __TEXT=13,188,415 B`）, `wall=9.24s`（首测 `10.53s`）, `max_rss=333MB`（首测 `331MB`）
- **Verify**: `Tier 1 PASS`（`12/12`, `254.8s`）, `test-gateway 90/90`（含 `content-length` 精确匹配与无 `transfer-encoding` 校验）, `test-state-runtime 33/33`, 四端交叉编译 PASS（`macos`/`x86_64-linux-gnu`/`aarch64-linux-gnu`/`x86_64-windows-gnu`）, `zxc lint 0 错`, `test:rules 44/44`, `REPO_RULES=PASS`, `AUDIT=PASS`

## 核心改动

- **消除每请求 `setsockopt` 与开启低延迟选项（`host/`）**：以建连一次性 `configureSocket` 替代原每请求 3 次 `setSocketTimeout` 调用（设置 `TCP_NODELAY=1`、`@hasDecl(SO, "NOSIGPIPE")` 条件设 `SO_NOSIGPIPE=1`、60s `RCVTIMEO`、30s `SNDTIMEO`），拆出 `sockopt.zx`/`timeval_sockopt.zx` 并物理删除 `header_timeout.zx` / `body_timeout.zx` / `timeout_tv.zx`。
- **连接级 Arena 复用与放开长连接上限**：在 `keep_alive.zx` 将 `max_requests_per_conn` 由 `1,000` 提至 `1,000,000`，建连分配连接级 `quota` 与 `conn_arena`，在 `request_scope.zx` 保持 `defer state.releaseRetired()` LIFO 序并归还 Arena、`scope.deinit()` 后以 `.{ .retain_with_limit = 524288 }` 复位复用；同步将 `output_capacity` 扩至 `8192`。
- **统一响应直走定长 `Content-Length`（`invoke/response/`）**：将全量响应（含浮点及 500 错误）统一至 `arena.allocator()` 支撑的 `std.Io.Writer.Allocating` 定长直写路径，移除 `respondStreaming` 分支及 `buffered.zx` / `has_float.zx` / `stream_options.zx`。
- **测试补强与 Diff**：升级 `routing.ts`（断言 `content-length` 与无 `transfer-encoding`）与 `request.ts`（定长解析支持管线后续帧）；生产 `.zig` `0` 改动，全为纯 ZX 逻辑收敛并物理移除 6 个过时 `.zx` 文件。
