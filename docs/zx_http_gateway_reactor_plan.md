# zray HTTP Gateway 原生跨平台事件反应器设计方案

## 1. 背景与根因诊断

基于在 Apple M6（12 核 / 24 GB / macOS 27.2.1）上完成的**微基准 + 一般业务（2.8–5.4 KB JSON）+ 高压大数据（64 KB POST / 128 KB GET）**三档实测，现行 `zray` HTTP Gateway（`std.Io.Threaded` + `std.http.Server`）与原生事件驱动方案差距根源在于 5 处框架/生成层瓶颈：

1. **每请求 3 次 `setsockopt` 系统调用**：`packages/genz/src/analysis/gateway/host/{keep_alive,header_timeout,body_timeout,timeout}.zx` 在每次请求循环内反复重置 `RCVTIMEO`/`SNDTIMEO`。
2. **强制 `transfer-encoding: chunked` 流出**：`packages/genz/src/analysis/gateway/invoke/response/validation.zx` 对已知长度响应仍走 `respondStreaming`，无法利用定长 `Content-Length` 直写。
3. **缺少套接字低延迟与信号屏蔽配置 + 每连接阻塞调度**：`packages/genz/src/analysis/gateway/host/{accept,connection_io}.zx` 未设置 `TCP_NODELAY=1` 与 `SO_NOSIGPIPE`（macOS/BSD），且使用每连接阻塞 `std.Io.Group.concurrent`，无法批量收割高并发或 16 路 HTTP/1.1 流水线请求。
4. **高频连接重建**：`packages/genz/src/analysis/gateway/host/limited_const.zx` 硬编码 `max_requests_per_conn = 1000`。
5. **每请求重复内存分配**：`packages/genz/src/analysis/gateway/host/request_scope.zx` 在单次请求路径上反复创建并销毁 `LimitedAllocator` 与 `state.request()`。

同时实测对比证明了**不引入第三方框架（`zap` / `zzz`）**：

- `zap` 在 64 KB POST 下跌至 9,640 RPS 并爆发 5,901 次真实错误；
- `zzz` 在 macOS `ReleaseFast` 编译报错且在 POST 粘包/断连测试下崩溃挂死；
- 纯 Zig 原生事件驱动原型（零第三方依赖、613 KB 二进制）在微基准流水线跑出 **3,733,759 RPS**（`zray` 的 10.8x）、业务 5.4 KB JSON 列表跑出 **226,676 RPS**（榜首）、64 KB POST 保持 **0 错误 / p99 8.30 ms**，且通过动态 64 槽分块池把峰值 RSS 压到 **11.16–23.06 MB**。

---

## 2. 三端统一架构（90% 共用协议核心 + 10% 编译期静态分派后端）

### 2.1 上层 90% OS 无关共享协议核心（`http_core`）

1. **按需分块动态连接池（`ChunkedConnPool`）**：
    - 每个 Worker 初始仅分配 1 块（64 槽，约 1 MB），并发升高时按块增量扩容（上限 16 块 = 1,024 槽/worker）。
    - 每槽固定 8 KB 读缓冲与 8 KB 写缓冲；遇到 >8 KB 业务/大包负载时动态借用/释放 `dyn_read` 与 `dyn_write`，连接空闲或关闭后及时回收，稳态峰值 RSS 控制在 11–24 MB 区间。
    - 维护显式 `in_flight` 计数器与 `close_after_write` 标志，确保异步完成端口（`io_uring` / `IOCP` / `RIO`）下 `close` 与槽位复用绝无 UAF/ABA 竞态。
2. **Worker 级可复用临时分配器（`WorkerScratch`）**：
    - 每个 Worker 持有一个持久化 `std.heap.ArenaAllocator`，每次请求结束后执行 `reset(.{ .retain_with_limit = 512 * 1024 })`：既保留已提交物理页消除 128 KB 大包场景每请求反复 `mmap`/`munmap` 的开支，又防止突发超大报文永久锁死 RSS。
3. **零拷贝 HTTP/1.1 解析与流水线批量序列化**：
    - 支持单个读缓冲内连续解析与执行多条 HTTP/1.1 流水线请求并合批写入写缓冲，单次系统调用发出；不完整的半包头/大包体自动无缝续接。

### 2.2 底层 10% 编译期 OS 静态分派后端

| 目标平台        | 首选后端（Primary）                         | 自动降级备选（Fallback）                   | 关键设计要点                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| :-------------- | :------------------------------------------ | :----------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **macOS / BSD** | `kqueue`                                    | —                                          | 主线程非阻塞 `accept` + `TCP_NODELAY` + `SO_NOSIGPIPE`，轮询将 `EVFILT_READ`（`EV_CLEAR` 边缘触发）投递给 `N` 个 Worker 各自独立 `kqueue`，大包写阻塞时按需挂 `EVFILT_WRITE \| EV_ONESHOT`。                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| **Linux**       | `io_uring`                                  | `epoll`（`EPOLLET` + `SO_REUSEPORT`）      | 启动时通过 `io_uring_setup` 探测内核/容器策略；可用则每个 Worker 独立 `SO_REUSEPORT` 监听 fd + `std.os.linux.IoUring` 批量 `submit_and_wait` 与 `copy_cqes`；若 `ENOSYS` 或 `EPERM`（受限容器 seccomp）则无缝降级为 `epoll` 边缘触发。                                                                                                                                                                                                                                                                                                                                                                                                          |
| **Windows**     | Winsock `RIO`（Registered I/O over `IOCP`） | 标准重叠 I/O `IOCP`（`WSARecv`/`WSASend`） | 以 **`IOCP` 为唯一底座**：<br>1. 通过 `RIORegisterBuffer` 预注册锁定每个 64 槽连接池块的连续 512 KB 读 slab 与 512 KB 写 slab；<br>2. 收发全部通过槽位自身的预注册 8 KB 切片提交 `RIOReceive`/`RIOSend`（>8 KB 大包通过同一槽位按 8 KB 分段流入 `dyn_read` / 分段发出 `dyn_write`，彻底避免共享大缓冲并发串扰），在 Worker 线程内以 `RIODequeueCompletion` 批量用户态收割，仅在队列排空后由 `RIONotify` 挂回 `IOCP` 休眠等待；<br>3. 若加载 `WSAID_MULTIPLE_RIO` 失败或网卡驱动不支持 `WSA_FLAG_REGISTERED_IO`，自动退回标准重叠 `WSARecv`/`WSASend` over `IOCP`，并在 GitHub Actions `windows-2025` 上执行 `RIO` vs `IOCP` 同机 A/B 基准对比。 |

---

## 3. 分阶段实施路线（`GW-1` – `GW-5`）

- **`GW-1`**：在 `skills/http-gateway-benchmark/native_reactor/` 落地完整的三端（Linux `io_uring`/`epoll`、Windows `RIO`/`IOCP`、macOS `kqueue`）纯 Zig 实现、协议单元测试与 `zig_std_baseline` 基准服务，通过 `.github/workflows/http-gateway-bench.yml` 在 GitHub Actions（`ubuntu-24.04`、`ubuntu-24.04-arm`、`windows-2025`、`macos-15`）完成自动化功能/压测与 A/B 实测。
- **`GW-2`**：清理现行 `packages/genz/src/analysis/gateway/` 5 项直接开销（移除每请求 `setsockopt`、定长响应直走 `Content-Length`、默认开启 `TCP_NODELAY`/`SO_NOSIGPIPE`、放开长连接上限、Worker 级缓冲复用）。
- **`GW-3`**：将经过三端 CI 验证的跨平台事件反应器集成至 `packages/genz/src/analysis/gateway/` 与 `packages/std/src/http/`，兼容 `useRequest` / `useSignal` / `useDeadline` 与 `State` 并发快照读写，全量跑通 `test-gateway`。
- **`GW-4`**：将 GitHub Actions 三端三档基准门禁接入正式 `zray` Gateway 编译产物，确认跨平台吞吐持平或反超 `zig_std`、0 错误且低 RSS。
- **`GW-5`（WebSocket 支持）**：**紧随 `GW-4` HTTP 全量验收完成后实施**——复用同一套跨平台原生反应器与动态连接池，补齐 `HTTP/1.1 Upgrade: websocket`（`101 Switching Protocols`）、全双工 RFC 6455 帧状态机及 `<Gateway protocol="websocket">` 运行时适配。

---

## 4. WebSocket（WS）现状与扩展兼容性说明

1. **当前现状（仅 HTTP/1.1，尚无 WebSocket 运行时）**：
    - `GW-1` 已验证的原生反应器、`packages/std/src/http/root.zig`（显式返回 `error.HttpUpgradeUnsupported`）及现行 `genz` Gateway 目前均**仅支持 HTTP/1.1**；
    - 不过编译器 RX 语法层（`packages/compiler/src/rx/root.zig` `Protocol` 枚举）已预先保留 `websocket` 协议标识。
2. **复用同一原生反应器扩展 WS 的天然优势**：
    - 本反应器底层连接池与三端事件循环（`kqueue`/`io_uring`/`epoll`/`RIO`/`IOCP`）本就面向全双工异步字节流设计，无需像 `std.http.Server` 那样每条长连接独占阻塞线程与大栈；
    - `GW-5` 只需在 `Conn` 上增加协议模式位（`http1` → 收到 `Upgrade: websocket` 并完成 SHA-1 `Sec-WebSocket-Accept` 握手回复 `101` 后就地切换为 `websocket` 帧状态机），即可零重连无缝支持双向推送与单机万级 WebSocket 长连接。

---

## 5. `GW-1` GitHub Actions 跨平台实测结论与 `GW-3` 优化要点

GitHub Actions 流水线（Run `49589374209`）已在 **Linux x86_64（`ubuntu-24.04`）、Linux ARM64（`ubuntu-24.04-arm`）、Windows x86_64（`windows-2025`）与 macOS ARM64（`macos-15`）** 4 个平台 100% 通过单元测试、7 路 SHA-256 协议一致、16 路流水线、碎片大包与断连风暴校验，并产出三档真实对比数据（全部 0 错误）：

1. **Windows（`IOCP` 底座 + `RIO` 快路径实测）**：
    - 在微基准与 2.8–5.4 KB 一般业务场景下，`RIO` 较标准 `IOCP` 领先 **+29%–47%**（Micro `98.4k` vs `76.2k` RPS，Business `85.7k` vs `61.3k` RPS），较 `zig_std` 领先 **+59%–79%** 且峰值 RSS 仅为 **9.1 MB**（`zig_std` 29.4 MB）。
    - 在 64–128 KB 大包场景下，`IOCP`（`12,008 RPS / 1,504 MB/s`, `11.96 MB` RSS）高于当前 `8 KB` 分段版本的 `RIO`（`6,564 RPS`），原因是 `RIO` 原型把 128 KB 拆成了 16 次 `8 KB` 提交而 `WSASend` 单次直发全缓冲。
    - **`GW-3` 结论**：正式落地保留 **`IOCP` 为底座 + `RIO` 为首选**，并在 `RIO` 路径为 `> 8 KB` 报文增加 `64–128 KB` 大槽注册缓冲或走 `IOCP` 大缓冲直发路径，即可兼得小包 +47% 与大包全速带宽。
2. **Linux（`io_uring` 首选 + `epoll` 自动降级实测）**：
    - 16 路流水线下 `io_uring` 与 `epoll` 在 x64/ARM64 均跑出 **2.36M–2.67M RPS**，达到 `zig_std`（573k–693k）的 **3.7–4.3 倍**，同时峰值 RSS 仅 **4.1–5.2 MB**（仅为 `zig_std` ~71–80 MB 的 **1/15**）。
    - `io_uring` 在一般业务与高压大包场景展现出显著更优的 **p99 尾延迟**（x64 大包下载 `11.50 ms` vs `epoll` `66.08 ms`，快 **5.7x**；ARM64 业务列表 `1.19 ms` vs `2.44 ms`，快 **2x**）。
    - 128 KB/64 KB 大包极限带宽上 `io_uring`/`epoll`（10.4k–12.2k RPS）低于 `zig_std`（20.8k RPS），根因是原型 `queueDynResponse` 对 `> 8 KB` 响应额外执行了 `gpa.alloc + @memcpy` 复制到 `dyn_write`；**`GW-3` 接入时改用零拷贝散列写出（直接从 worker `Arena` 缓冲分块发送或 `sendmsg`/`writev`）即可消除额外拷贝与堆分配。**
