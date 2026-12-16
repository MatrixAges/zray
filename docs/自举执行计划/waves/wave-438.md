# Wave 438: GW-4 正式 Gateway 跨平台 CI 全套测试与三档 Benchmark 验收

**结论**：完成 `GW-4`——将测试/压测底座统一切换至正式 `packages/std/src/gateway/` 实现并修复大包 RSS、高并发写公平性、半关闭 EOF 冲刷与 Windows RIO 优雅停机，Linux x64/ARM64、Windows x64 与 macOS ARM64 全量测试 `4/4 PASS` 且多平台三档 Benchmark 零错误通过。

- **CI Tests (`run 49686753833`)**：`linux-x64`（`io_uring`+`epoll`）、`linux-arm64`（`io_uring`+`epoll`）、`windows-x64`（`rio`+`iocp` 含干净停机）与 `macos-arm64`（`kqueue`）`4/4` 绿灯，覆盖 6 组单元/回环测试、7 路由 SHA-256 一致性与连接边界压测
- **CI Benchmarks (`run 49681208804`)**：全平台 `0` 错误——`linux-x64` Pipe16 `zray_epoll` `3,281,090` / `zray_io_uring` `3,209,643` RPS（对比 `zig_std` `880,966`）、Large `wrk` `18,325` RPS（`2,304 MB/s`, `3.81 MB` RSS）；`linux-arm64` Pipe16 `2,788,201` / `2,624,449` RPS（对比 `689,608`）、Large `wrk` `21,427` RPS（`2,693 MB/s`, `3.73 MB` RSS）；`windows-x64` `zray_rio` Micro `89,645`/`88,073`（`9.55 MB`）与 Business `70,995`/`51,274`（`10.38 MB`）显著反超 `zig_std`（`50,452`/`48,329`, `25.06 MB`），Large `7,587`/`8,216`（`23.38 MB`），`zray_iocp` `8,287`/`7,231`（`15.32 MB`）
- **Local macOS Apple M6 (12c)**：正式 `zxc` 编译 `zray <Gateway>`（`490,944 B`，四端交叉编译 PASS）Pipe16 `3,665,050` RPS（`10.56 MB`，`5.54x` `zig_std` `661,625`）、`biz_get` `268,942`、`large_post` `72,966`（`4,592 MB/s`）；`kqueue` 修复后 12w Large Peak RSS `11.14 MB`（`large_get` `9,482 MB/s`）

## 核心改动

- **测试/基准底座并轨与门禁（`skills/http-gateway-benchmark/`、`.github/workflows/gateway-{test,bench}.yml`）**：物理删除原型重复后端，统一链接 `packages/std` `"gateway"` 模块；增加 `0` 错误与 `256 MB` RSS 硬阻断、Windows 进程树超时回收与逐项诊断日志。
- **零泄漏与读写公平性（`packages/std/src/gateway/backend_{linux,kqueue}.zig`）**：每次 `.send_ready` 冲刷后即刻重置 `WorkerScratch`（Linux `epoll` Large RSS 降 **395x**：`1,504.54 MB -> 3.81 MB`），并对单事件连续响应加 `4` 次让渡上限及写背压互斥（消除 `linux-x64` `epoll/wrk/large_get` 全部 `18` 例超时错）。
- **半关闭 EOF 收尾一致化（`backend_{kqueue,linux,windows}.zig`、`{gateway,reactor}_test.zig`）**：四端统一在缓冲消费完且无待发字节后向 `Handler.onRead(..., 0, ...)` 通知半关闭冲刷尾包 `400`，并补齐确定性延迟 EOF 回环回归。
- **Windows RIO/IOCP 稳定性闭环（`packages/std/src/gateway/backend_windows.zig`）**：修正 IOCP `lpOverlapped` 以 `usize` 传递 `SOCKET` 对齐恐慌，补齐 RIO `136 KB` 固定大槽零分配发送，并以阻塞 `accept()` + 原子关闭监听套接字 watcher 彻底解决 `WSA_FLAG_REGISTERED_IO` 下停机卡死。
- **Diff**：本阶段跨多轮修复与文档收口覆盖 `packages/std/src/gateway/`、`packages/std/build.zig`、`packages/test/tests/standard/gateway/reactor_test.zig`、`skills/http-gateway-benchmark/`、`.github/workflows/gateway-{test,bench}.yml` 及进度文档。
