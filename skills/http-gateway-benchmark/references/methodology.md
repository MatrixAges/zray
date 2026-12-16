# HTTP Gateway 基准测试方法学与口径说明

## 1. 仓库拉取与隔离规则

- 拉取外部框架（如 `http.zig`、`zap`、`zzz`）时，统一使用 HTTPS 浅克隆：
    ```bash
    git clone --depth 1 https://github.com/karlseguin/http.zig.git
    git clone --depth 1 https://github.com/zigzap/zap.git
    git clone --depth 1 https://github.com/tardy-org/zzz.git
    ```
- 所有第三方源码、下载的官方 Zig 工具链、压测服务端源代码、编译产物及原始 JSON/Markdown 结果必须存放在仓库外的临时/scratch 目录（例如 `/tmp/` 或会话 scratch 目录），严禁污染版本控制工作区。

## 2. 本机资源预算与公平配置

以 12 核 Apple Silicon（如 Apple M6 / 24 GB RAM）同机压测为例：

- **客户端 vs 服务端核数配比**：
    - 压测客户端（`oha` / `wrk`）使用 `4` 个工作线程（`-t 4` / tokio worker 4 线程或默认）。
    - 服务端多线程框架（`http.zig`、`zap`、`zzz` 及优化原型）统一配置 `8` 个工作线程（`workers=8` / `threads=8`），与客户端 `4` 线程形成 `8 + 4 = 12` 核配比，避免同机压测互相抢核产生剧烈抖动。
    - `zray` 与 `zig_std` 使用 Zig 标准库 `std.Io.Threaded` 自动并发调度池，实际并发线程数在报告中如实记录。
- **优化级别**：所有对比目标统一开启最高运行期优化（`zray` 使用 `--optimize fast`，Zig 目标使用 `-Doptimize=ReleaseFast`）。

## 3. 逐轮隔离与预热统计

1. **串行启停**：同一时间只启动一个待测服务进程，启动后先轮询 TCP 端口就绪，再使用 `GET /plaintext`、`GET /json`、`POST /echo` 验证 HTTP `200` 与响应体逐字节一致。
2. **预热（Warmup）**：每个压测档位前先跑一轮 `2s` 预热，使线程/连接池、内存分配器与 CPU 睿频进入稳态，不计入成绩。
3. **多轮中位数**：每个并发档位连续跑 `3` 轮正式测量（建议每轮 `8s–10s`），统计 **Median RPS**、**Min–Max**、**p50 / p95 / p99 / p99.9 延迟** 以及 **Non-2xx / Error 计数**。
4. **上限探测（Ceiling Discovery `--ramp` / `conn_ceiling.py`，核心准则）**：**基准测试的核心目的是探测系统真实上限，而不是只跑固定低并发点测。** 启用 `--ramp` 后脚本从 `--ramp-start` 开始按 `--ramp-factor`（默认 `2x`）自动并发爬坡（同时可配 `--pipeline-ramp 8,16,32,64` 扫流水线深度），持续递增直至出现以下任一真实拐点才停止并如实报告 `stop_reason`：
    - `saturated`：连续 2 档 RPS 提升 `< 3%`（已摸到纯吞吐/CPU 天花板）；
    - `degraded`：吞吐相对峰值回落超过 `12%`（过载抖动拐点）；
    - `error_threshold`：非 200 / 传输错误率超过 `--error-rate-stop`（暴露硬极限）；
    - `os_fd_limit` / `max_cap_reached`：达到系统/安全上限。
    - 必须同时输出 **峰值 RPS（`Peak RPS @ c`）**、**零错误最高上限（`Zero-Err Max @ c`）**、**满足延迟 SLO 的可持续吞吐（`Sustainable RPS <= p99`）**、**峰值带宽（`MB/s`）** 及 **拐点并发数（`Breaking @ c`）**。
5. **最大并发连接容量上限探测（`conn_ceiling.py`）**：按波次逐步建立并校验真实 Keep-Alive 长连接（`1,000 -> 1,500 -> 2,250 ...`，每波抽样做活性请求并采样服务器 RSS），直到建连失败、`liveness_dropped` 或触及内存/FD 安全阈值，测出真实的 **最大可用连接数上限（`Max Verified Conns`）** 与 **单连接内存（`KB / Conn`）**。
6. **双压测器交叉验证与 Pipeline 极限模式**：使用 `oha` 获取完整 JSON 分位统计（注意 `oha` 在固定时长 `-z` 结束时会主动 cancel 正在进行的 `c` 个请求并记入 `errorDistribution["aborted due to deadline"]`，这属于客户端正常收尾而非服务端错误，脚本已将其剔除出 `errors` 计数），同时使用 `wrk` 对 `plaintext` 与 `json_get` 做峰值吞吐复核。由于 macOS 本机环回非流水线压测约在 200k–230k RPS 处触及内核 TCP RTT 天花板，必须追加 `--pipeline-ramp 8,16,32,64` 扫描对比才能拉出框架之间的真实 CPU/系统调用天花板。

## 4. macOS 环回压测常见陷阱

- **`kern.ipc.somaxconn` 默认偏小（macOS 默认 `128`）**：高并发瞬间建连（尤其是短连接或频繁断连重连）极易触发 SYN backlog 溢出或连接重置。因此：
    1. 必须在报告中记录当前 `sysctl kern.ipc.somaxconn`；
    2. 压测默认使用 HTTP/1.1 Keep-Alive 长连接复用；若某服务端人为设置极小的 `max_requests_per_conn`（例如 1000 次即强制关闭重连），会在 `100k+ RPS` 下每秒强迫上百次 TCP 重建，这正是需要暴露出的真实瓶颈，不应替服务端屏蔽。
- **`SO_REUSEPORT` 在 Darwin（macOS）上的行为**：macOS 与 Linux 的 `SO_REUSEPORT` 调度语义不同；若多进程各自 bind 同端口，macOS 内核可能出现负载倾斜。因此多核服务在 macOS 上优先采用“单进程单监听 socket + 多线程”或“共享非阻塞 listener / 多线程 kqueue accept”模式，或明确实测两种策略差异。
- **客户端端口耗尽（`TIME_WAIT`）**：只要保持 Keep-Alive 且服务端不频繁主动断开连接，`64` / `256` / `1024` 并发在本地环回不会耗尽临时端口；若错误率不为 0，需单独单列说明原因。

5. **一般业务（中小数据）与高压大数据负载口径**：
    - `business` 档（2–5 KB JSON）推荐并发 `64, 256, 512`，重点对比结构体序列化分配器策略与请求级 arena 复用效率；
    - `large` 档（64 KB 上传 / 128 KB 下载）推荐并发 `16, 64, 256`，除 RPS 与 `p99` 外必须同时报告有效吞吐带宽（`MB/s`）与峰值 RSS，确认大报文分段读写与连接池内存回收是否存在泄漏或拥塞。

6. **跨平台底层事件模型与 Windows `RIO` vs `IOCP` 对比口径**：
    - **Linux**：优先使用 `io_uring`（可配注册缓冲区/固定 fd），若容器 seccomp 拦截 `io_uring_setup` 返回 `ENOSYS`/`EPERM`，运行期自动回退至 `epoll` + `SO_REUSEPORT`。
    - **Windows**：`IOCP` 是唯一且最优的底层异步完成通知基石；`Winsock Registered I/O (RIO)` 本质上仍挂在 `IOCP`（通过 `RIONotify` 唤醒）之上，通过预先页锁定/注册缓冲区（`RIORegisterBuffer`）及用户态无锁环形队列批量收割完成事件（`RIODequeueCompletion`）消除了每次 I/O 的内核缓冲区锁定与 IRP 分配开销。在微报文高并发（64B–4KB）与零拷贝大缓冲（64–128KB）下，`RIO` 相比普通重叠 `WSARecv`/`WSASend` IOCP 具备更低的内核态切换与更高吞吐，但需注意预注册槽位内存上限、连接动态扩缩与虚拟化网卡兼容——因此在 `windows-latest` GitHub Actions runner 上须同时保留普通 `IOCP` 作为安全兜底并对两种实现做同口径 A/B 基准对比。

## 5. 环境披露模板

每份正式报告须包含以下字段：

- CPU 型号、物理/逻辑核数、内存大小、操作系统与内核版本
- `sysctl kern.ipc.somaxconn` 与进程 `ulimit -n`
- 各待测服务的编译器版本（精确到 `zig version`）、框架 Git Commit SHA、二进制大小（Bytes）与配置参数
- 压测工具精确版本（`oha --version`、`wrk --version`）
