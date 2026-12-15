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
# 1) 非流水线全套基准（oha + wrk）
python3 "$skill_dir/scripts/run_bench.py" \
  --manifest /path/to/scratch/servers.json \
  --out /path/to/scratch/results/baseline.json \
  --markdown /path/to/scratch/results/baseline.md \
  --duration 8 \
  --warmup 2 \
  --runs 3 \
  --concurrencies 64,256,1024 \
  --client-threads 4

# 2) HTTP/1.1 Pipeline 极限吞吐模式（跳过 oha，专注剥离 loopback RTT 的服务端纯 CPU 天花板）
python3 "$skill_dir/scripts/run_bench.py" \
  --manifest /path/to/scratch/servers.json \
  --out /path/to/scratch/results/pipeline16.json \
  --markdown /path/to/scratch/results/pipeline16.md \
  --skip-oha \
  --wrk-pipeline 16 \
  --duration 5 \
  --warmup 2 \
  --runs 3 \
  --concurrencies 64,256 \
  --client-threads 4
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

## 标准测试场景

1. **`plaintext` (`GET /plaintext`)**：最小请求与静态响应路径，衡量连接管理、事件循环、HTTP 解析/写回与系统调用开销。
2. **`json_get` (`GET /json`)**：返回标准 JSON 对象 `{"message":"Hello, World!"}`，验证头部与 JSON 媒体类型开销。
3. **`json_post` (`POST /echo`)**：提交 `{"message":"hello","count":42}`，服务端实际反序列化并重新序列化返回 `{"count":42,"message":"hello"}`，衡量请求体读取、分配器重置与 JSON 编解码路径。

每个场景在多个并发档位（默认 `64`、`256`、`1024`）下执行：

- 预热 1 轮（默认 `2s`），随后执行 `3` 轮正式测试（默认每轮 `8s`），取 **中位数 RPS** 与 **min/max 波动范围**；
- `oha` 负责输出高精度延迟分位（p50 / p95 / p99 / p99.9）与错误率（脚本自动将 `oha` 压测到点时主动取消在途任务的 `aborted due to deadline` 与真正的服务端传输/非 200 错误拆开统计，避免误判）；
- `wrk -t<client_threads> -c<C> -d<duration>s --latency` 对 `plaintext` 与 `json_get` 做交叉验证，确认并非客户端（`oha`）成为发压瓶颈；
- `--wrk-pipeline <N>`（推荐 `16`）使用 HTTP/1.1 请求流水线绕开本地环回单请求一次 RTT 的系统调用上限，直接暴露服务端 HTTP 解析、序列化、分配器与事件循环的真实 CPU 极限；
- 测试期间通过 `ps -o rss=` 采样服务端进程常驻内存（稳态与峰值 RSS）。

## 公平性与防误判规则

详细方法学、CPU 核数配比与 macOS 环回调优注意事项见 [基准测试方法学](references/methodology.md)。执行前务必确认：

1. **无后台构建竞争 CPU**：测试前检查 `ps aux | grep -E "zig|zxc"`，确保无并行编译/全量测试占核。
2. **文件描述符上限**：脚本自动提升 `RLIMIT_NOFILE` 至 `>= 16384`，避免高并发 `c=1024` 出现客户端或服务端 `EMFILE`。
3. **协议字节完全一致**：所有对比服务端必须返回相同状态码、`Content-Type: application/json` 与逐字节一致的响应体（含 JSON 字段顺序）。
4. **明确披露环境差异**：如同一框架使用不同 Zig 版本、或 macOS 上 `kqueue` 与 Linux `io_uring` 的架构差异，必须在报告中明示。
