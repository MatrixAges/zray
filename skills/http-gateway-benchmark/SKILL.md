---
name: http-gateway-benchmark
description: 对 zray HTTP Gateway 与原生 Zig std.http.Server、http.zig、zap、zzz 进行可复现的高并发基准测试与归因对比。适用于评估网关吞吐（RPS）、尾延迟（p50/p95/p99/p99.9）、内存占用（RSS）及优化前后回归验证。
---

# HTTP Gateway 严肃并发基准测试

用于在本地同机或隔离环境下，以严格对等的协议字节输出、并发配置与多轮统计口径，对比 `zray` 原生 HTTP Gateway 与 Zig 生态代表性高性能 HTTP 服务（`std.http.Server`、`http.zig`、`zap`、`zzz`）。

## 前置依赖

- 压测工具：`oha`（JSON 结构化统计与分位延迟）与 `wrk`（C/LuaJIT 事件循环交叉验证吞吐上限）。macOS 可通过 `brew install wrk oha` 安装。
- 第三方源码拉取规范：**拉取任何对比框架源码时一律使用 `git clone --depth 1 https://...`**（走 HTTPS 浅克隆，严禁把第三方仓库、临时编译器工具链或二进制产物放入主代码仓库）。
- 若待测框架尚不支持最新 Zig 版本（如 `zap` 基于 Zig `0.16.0`），为其下载官方对应版本工具链至隔离临时目录编译，严禁魔改框架内部源码。

## 快速运行

基准脚本位于本 skill 的 `scripts/run_bench.py`（纯 Python 3 标准库，无第三方依赖）。先把 `skill_dir` 设为当前 `SKILL.md` 所在目录：

```bash
# 1) 自适应上限探测（推荐，自动爬坡寻顶至饱和/性能降速/错误拐点/OS FD 极限，不做固定低并发点测）
python3 "$skill_dir/scripts/run_bench.py" \
  --manifest /path/to/scratch/servers.json \
  --suite business \
  --ramp --ramp-start 16 --ramp-factor 2 --ramp-max 16384 \
  --out /path/to/scratch/results/business_ceiling.json \
  --markdown /path/to/scratch/results/business_ceiling.md \
  --duration 5 --warmup 2 --runs 3 \
  --client-threads 4

# 2) HTTP/1.1 Pipeline 深度 + 并发二维上限扫描（剥离 RTT，测纯 CPU/系统调用极限天花板）
python3 "$skill_dir/scripts/run_bench.py" \
  --manifest /path/to/scratch/servers.json \
  --ramp --ramp-start 32 --ramp-factor 2 \
  --pipeline-ramp 8,16,32,64 \
  --skip-oha \
  --duration 5 --warmup 2 --runs 3 \
  --client-threads 4 \
  --out /path/to/scratch/results/pipe_ceiling.json \
  --markdown /path/to/scratch/results/pipe_ceiling.md

# 3) 最大并发 Keep-Alive 长连接容量上限探测（逐步建连 + 活性检查 + 每连接内存统计）
python3 "$skill_dir/scripts/conn_ceiling.py" \
  --bin /path/to/server_zray \
  --port 18086 \
  --start 1000 --step-factor 1.5 --max-conns 65536 --max-rss-mb 2048 \
  --out /path/to/scratch/results/conn_ceiling.json
```

### `servers.json` 清单格式

```json
{
    "expected": {
        "plaintext": "\"Hello, World!\"",
        "json_get": "{\"message\":\"Hello, World!\"}",
        "json_post_body": "{\"message\":\"hello\",\"count\":42}",
        "json_post_response": "{\"count\":42,\"message\":\"hello\"}"
    },
    "servers": [
        {
            "name": "zray",
            "label": "zray Gateway (current)",
            "port": 18081,
            "bin": "/path/to/server_zray",
            "args": [],
            "zig_version": "0.17.1",
            "notes": "zxc build --optimize fast"
        }
    ]
}
```

## 标准测试场景（3 档负载 `--suite`）

支持通过 `--suite micro|business|large|all` 分层测量：

### 1. 极限微基准（`--suite micro`）

1. **`plaintext` (`GET /plaintext`)**：最小请求与静态响应路径，衡量连接管理、事件循环、HTTP 解析/写回与系统调用开销。
2. **`json_get` (`GET /json`)**：返回标准 JSON 对象 `{"message":"Hello, World!"}`，验证头部与 JSON 媒体类型开销。
3. **`json_post` (`POST /echo`)**：提交 `{"message":"hello","count":42}`，服务端实际反序列化并重新序列化返回 `{"count":42,"message":"hello"}`。

### 2. 一般业务场景（中小数据 `--suite business`）

4. **`biz_get` (`GET /biz/list`)**：每次请求动态构造并序列化 **32 条嵌套结构化业务对象**（约 **5.4 KB** JSON），衡量真实业务列表接口的内存分配与序列化成本。
5. **`biz_post` (`POST /biz/submit`)**：每次提交 16 条明细（约 **2.8 KB** JSON），服务端解析结构体、遍历计算总金额与条目数并重新序列化返回（约 **2.8 KB**），衡量中小报文解析 + 业务计算 + 输出全链路。

### 3. 高压大数据传输场景（`--suite large`）

6. **`large_get` (`GET /large`)**：每次请求序列化并回传 **128 KB**（131,098 B）JSON 大响应，衡量大缓冲写回、分段发送（`EAGAIN` / `EVFILT_WRITE`）与带宽（`MB/s`）。
7. **`large_post` (`POST /large`)**：每次上传 **64 KB**（65,555 B）JSON，服务端完整读取并解析校验长度后再序列化返回 **64 KB** 响应，衡量大请求体接收重组、动态内存回收与双向带宽压力。

每个场景在多个并发档位（默认 `64`、`256`、`1024`）下执行：

- 预热 1 轮（默认 `2s`），随后执行 `3` 轮正式测试（默认每轮 `8s`），取 **中位数 RPS** 与 **min/max 波动范围**；
- `oha` 负责输出高精度延迟分位（p50 / p95 / p99 / p99.9）与错误率（脚本自动将 `oha` 压测到点时主动取消在途任务的 `aborted due to deadline` 与真正的服务端传输/非 200 错误拆开统计，避免误判）；
- `wrk -t<client_threads> -c<C> -d<duration>s --latency` 对 `plaintext` 与 `json_get` 做交叉验证，确认并非客户端（`oha`）成为发压瓶颈；
- `--wrk-pipeline <N>`（推荐 `16`）使用 HTTP/1.1 请求流水线绕开本地环回单请求一次 RTT 的系统调用上限，直接暴露服务端 HTTP 解析、序列化、分配器与事件循环的真实 CPU 极限；
- 测试期间通过 `ps -o rss=` 采样服务端进程常驻内存（稳态与峰值 RSS）。

## 跨平台原生架构与 GitHub Actions 矩阵验证

本基准套件适配 **Linux / macOS / Windows**（`run_bench.py` 自动识别各平台 CPU/内存/RSS 采集并在缺少 `wrk` 的环境如 Windows 上优雅退化为 `oha` 主测）：

- **macOS / BSD**：`kqueue` 多反应堆（主接收轮询分发 + 每工作线程独立 `kqueue`）。
- **Linux**：**`io_uring` 优先**（批提交与注册缓冲）+ **`epoll` 自动运行期降级备选**（在容器禁用 `io_uring` 返回 `ENOSYS`/`EPERM` 时无感切回 `epoll` + `SO_REUSEPORT`）。
- **Windows**：**以 `IOCP`（`AcceptEx` + 完成端口）为基石，优先评估/启用 Winsock `RIO`（Registered I/O）**，并在 GitHub Actions `windows-latest` runner 上通过 `RIO` vs 标准重叠 `WSARecv`/`WSASend` IOCP 的 A/B 实测决定默认快路径。
- **GitHub Actions CI 接入蓝图**：测试与压测分离为两条独立工作流——`.github/workflows/gateway-test.yml`（快速运行 `zig build test` + `scripts/test_reactor.py`，仅做正确性验证）与 `.github/workflows/gateway-bench.yml`（纯手动 `workflow_dispatch` 触发，默认 `--mode ceiling` 调用 `scripts/run_ci_bench.py` 在 `ubuntu-24.04` / `ubuntu-24.04-arm` / `windows-2025` / `macos-15` 执行自适应爬坡上限探测与连接容量寻顶，避免日常开发频繁耗时跑压测）。

### 原生反应器测试与 CI 一键执行

```bash
# 1. 构建跨平台原生反应器与 std.http.Server 对比基线
zig build --build-file "$skill_dir/native_reactor/build.zig" -Doptimize=ReleaseFast
zig build test --build-file "$skill_dir/native_reactor/build.zig"

# 2. 全量协议/断连/流水线/大包/SHA-256 一致性校验
python3 "$skill_dir/scripts/test_reactor.py" \
  --reactor "$skill_dir/native_reactor/zig-out/bin/zray_reactor" \
  --baseline "$skill_dir/native_reactor/zig-out/bin/zig_std_baseline"

# 3. 三档吞吐/带宽/流水线/并发连接容量 全量上限探测（默认 --mode ceiling）
python3 "$skill_dir/scripts/run_ci_bench.py" \
  --reactor "$skill_dir/native_reactor/zig-out/bin/zray_reactor" \
  --baseline "$skill_dir/native_reactor/zig-out/bin/zig_std_baseline" \
  --mode ceiling \
  --out-json /tmp/ci_bench.json \
  --out-md /tmp/ci_bench.md
```

## 公平性与防误判规则

详细方法学、CPU 核数配比与 macOS 环回调优注意事项见 [基准测试方法学](references/methodology.md)。执行前务必确认：

1. **无后台构建竞争 CPU**：测试前检查 `ps aux | grep -E "zig|zxc"`，确保无并行编译/全量测试占核。
2. **文件描述符上限**：脚本自动提升 `RLIMIT_NOFILE` 至 `>= 65536`（`conn_ceiling.py` 尝试拉至 `131072`），并对压测并发上限按 `nofile // 3` 自适应防自锁。
3. **协议字节完全一致**：所有对比服务端必须返回相同状态码、`Content-Type: application/json` 与逐字节一致的响应体（含 JSON 字段顺序）。
4. **明确披露环境差异**：如同一框架使用不同 Zig 版本、或 macOS 上 `kqueue` 与 Linux `io_uring` 的架构差异，必须在报告中明示。
