# Wave 477: 修通其余 7 项历史测试失败并完结 `[x] 测试聚合器修复`

**结论**：全面修复 `测试聚合器修复` 所列其余 7 项历史失败（含 `std/gateway` `kqueue`/`linux` >8 KB 报文提前 `peer_eof` 截断与 `compiler` 并行预分析非线程安全分配器竞争两处真缺陷，以及清单/URL/CLI/集合迭代夹具对齐），全部 7 项及其联动套件、`verify_tier1`（12/12）与 `test:rules`（49/49）全绿并勾选 `[x] 测试聚合器修复`。

- **Smoke / Perf**: `STAGE1_SMOKE=PASS`（`wall=9.96s`、`max_rss=335MB`、`bin=12.79MB`，CLI `19,022,624 B`）；`verify_tier1.py` 总耗时 `367.8s`
- **Verify**: `test-rx-parallel-inference` **106/106 PASS**；`test-application-json-gateway` **52/52 PASS**（含 `large_prefix_finite_after_error`）；`test-url-api-library` **6,193/6,193** + `test-url-api-native` **6,193/6,193 PASS**；`test-package-manifest-resources` / `test-process-entry`（46/46）/ `test-iterate`（含 5/5 CLI）/ `test-iterate-calls`（12 组 + 11/11 `list_alias` + CLI）/ `test-primitive-libraries`（含 1,230 浮点比较）/ `test-object-shorthand` **全过**；`verify_tier1.py` **12/12**；`npm run test:rules` **49/49**；`REPO_RULES=PASS`（`unref=0`）；`AUDIT=PASS`

## 核心改动

- **网关 `peer_eof` 延迟置位与并行分配器同步**：[backend_kqueue.zig](../../../packages/std/src/gateway/backend_kqueue.zig) 与 [backend_linux.zig](../../../packages/std/src/gateway/backend_linux.zig) 将 `peer_eof` 标记延后至 `recv`/`recvfrom` 排空循环之后，消除 >8 KB HTTP 请求在首个 8192 B 分片触发误报 `400 Bad Request`；[ahead.zig](../../../packages/compiler/src/rx/analysis/project/mixed/ahead.zig) 新增 `SyncedAllocator` 自旋锁包装 worker arena 的底层 `backing` 分配器，消除多线程并发预分析 `FailingAllocator` 计数竞争。
- **清单与 URL 测试对齐**：[manifest_resources.zig](../../../packages/test/build/manifest_resources.zig) 与 [exports_test.zig](../../../packages/test/tests/package_manifest/resources/exports_test.zig) 对接 `parsePackageManifest`/`scanManifestLayout` 并保留 6 组 OOM 失败检查；[library_test.ts](../../../packages/test/tests/standard/url/api/library_test.ts) 直接校验 `u8[]` JSON 数组；[emit_control_tests.ts](../../../packages/test/src/emit_control_tests.ts) 与 [emit_floating_tests.ts](../../../packages/test/src/emit_floating_tests.ts) 改为按值输出结构体字面量。
- **CLI 参数断言与集合迭代所有权/零步别名对齐**：[run_test.ts](../../../packages/test/tests/runtime/process_entry/run_test.ts) 更新 5 条 `--result` 报错断言；[list.zx](../../../packages/test/tests/collections/iterate/fixtures/list.zx) 与 [cli_test.ts](../../../packages/test/tests/collections/iterate/cli_test.ts) 显式 `copy(in.values)`；[list_alias_main.zx](../../../packages/test/tests/collections/iterate_calls/fixtures/list_alias_main.zx) 保持 `in.values` 零步零拷贝并用 `old_first`/`old_total` 提前读取规避写后读冲突；同步勾选 [todos_self_hosted.md](../../todos_self_hosted.md) `[x] 测试聚合器修复`。
- **Diff**: 13 changed files（`+197/-113`）+ 本波归档，零 `--serve` 或 worktree 残留。
