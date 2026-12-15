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
4. **双压测器交叉验证与 Pipeline 极限模式**：使用 `oha` 获取完整 JSON 分位统计（注意 `oha` 在固定时长 `-z` 结束时会主动 cancel 正在进行的 `c` 个请求并记入 `errorDistribution["aborted due to deadline"]`，这属于客户端正常收尾而非服务端错误，脚本已将其剔除出 `errors` 计数），同时使用 `wrk` 对 `plaintext` 与 `json_get` 做峰值吞吐复核。由于 macOS 本机环回非流水线压测约在 200k–230k RPS 处触及内核 TCP RTT 天花板，必须追加 `--wrk-pipeline 16` 对比才能拉出框架之间的真实 CPU/系统调用差距。

## 4. macOS 环回压测常见陷阱

- **`kern.ipc.somaxconn` 默认偏小（macOS 默认 `128`）**：高并发瞬间建连（尤其是短连接或频繁断连重连）极易触发 SYN backlog 溢出或连接重置。因此：
    1. 必须在报告中记录当前 `sysctl kern.ipc.somaxconn`；
    2. 压测默认使用 HTTP/1.1 Keep-Alive 长连接复用；若某服务端人为设置极小的 `max_requests_per_conn`（例如 1000 次即强制关闭重连），会在 `100k+ RPS` 下每秒强迫上百次 TCP 重建，这正是需要暴露出的真实瓶颈，不应替服务端屏蔽。
- **`SO_REUSEPORT` 在 Darwin（macOS）上的行为**：macOS 与 Linux 的 `SO_REUSEPORT` 调度语义不同；若多进程各自 bind 同端口，macOS 内核可能出现负载倾斜。因此多核服务在 macOS 上优先采用“单进程单监听 socket + 多线程”或“共享非阻塞 listener / 多线程 kqueue accept”模式，或明确实测两种策略差异。
- **客户端端口耗尽（`TIME_WAIT`）**：只要保持 Keep-Alive 且服务端不频繁主动断开连接，`64` / `256` / `1024` 并发在本地环回不会耗尽临时端口；若错误率不为 0，需单独单列说明原因。

## 5. 环境披露模板

每份正式报告须包含以下字段：

- CPU 型号、物理/逻辑核数、内存大小、操作系统与内核版本
- `sysctl kern.ipc.somaxconn` 与进程 `ulimit -n`
- 各待测服务的编译器版本（精确到 `zig version`）、框架 Git Commit SHA、二进制大小（Bytes）与配置参数
- 压测工具精确版本（`oha --version`、`wrk --version`）
