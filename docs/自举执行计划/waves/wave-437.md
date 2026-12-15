# Wave 437: GW-3b Gateway 代码生成接入跨平台反应器与构建管线修复

**结论**：完成 `GW-3b`——将 `packages/genz/src/analysis/gateway/` 正式接入 `zxc_standard.gateway.serveHttp` 跨平台反应器并整片移除旧 `std.http.Server` / `http` / `LimitedAllocator` 代码生成，同时落地诊断报告两项构建管线修复（`packages/test` 分片构建 `cli_dependency` 与 `verify_tier1` 官方 Zig 压缩包缓存）；`test-gateway 90/90`、`test-state-runtime 33/33`（`S5a 7,524 rps`）、四端交叉编译与 Tier 1 `12/12` 全绿（`test-verification` 由 180s+ 超时降至 `2.0s`）。

- **Smoke**: `bin=12.74 MB`（`Segment __TEXT=13,149,421 B`, 较 W436 缩减 ~39 KB）, `wall=10.59s`（首测 `9.60s`）, `max_rss=334MB`
- **Verify**: `Tier 1 PASS`（`12/12`, `371.7s`）, `test-gateway-reactor` Safe+Small 零泄漏, `test-gateway 90/90`, `test-state-runtime 33/33`（`S5a rps=7524`, `S5c PASS`）, 四端交叉编译 PASS（`aarch64-macos` `544,976 B`）, `test:rules 45/45`, `unref=0`, `REPO_RULES=PASS`, `AUDIT=PASS`

## 核心改动

- **构建管线与缓存修复（`packages/test/build.zig`、`packages/test/build/zxc.zig`、`scripts/verify_tier1.py`）**：`cli_dependency` 补传 `.@"generated-partitions" = partitions` 并切换全仓测试 `namedLazyPath("zxc")` 调用；`verify_tier1.py` 缓存并校验官方 Zig 归档（含 macOS `curl` 兜底），彻底消除 `test-verification` 单体编译卡顿与重复下载重压。
- **运行时适配补全（`packages/std/src/gateway/{pool,http1,root}.zig`）**：新增 `LimitedAllocator`（32 MB 单请求配额）、`HttpRequest.socketHandle()`、`HttpResponse.respond` / `closeAfterSend` 及空响应防护，单测覆盖配额与大包 scratch 写出。
- **Gateway 代码生成正式切换（`packages/compiler/src/backends/zig/library.zig`、`packages/genz/src/analysis/gateway/`）**：`Gateway.assemble` 统一注入 `zxc_standard`；`dispatch` / `invoke` 直接消费 `HttpRequest` / `HttpResponse`（`Scope.initBorrowed` 零分配接入 `useRequest` / `useSignal` / `useDeadline`），删除旧 `gateway/http/` 与 `gateway/host/` 阻塞事件循环（净删 60+ 冗余 `.zx`/`.rx` 文件，生成物 `main.zig` 直调 `serveHttp`）。
- **Diff**: 跨仓含监控轮转与文档共百余文件，代码改动围绕 `packages/std/src/gateway/`、`packages/genz/src/analysis/gateway/`、`packages/compiler/src/backends/zig/library.zig` 与 `packages/test/build/`；四端静态分析与 `unref=0` 零退化。
