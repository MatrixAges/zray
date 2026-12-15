# Wave 417 (`S2-rev` Wave 2)

**结论**：完成 `S2-rev` 第二波并勾选 `[x] S2-rev`——将全仓 `compiler`/`genz`/`cli`/`test` 中的无参 capability hooks（`useFs`/`useClock`/`useHttp`/`useProcess`/`useEnv`/`useChildProcess`/`useRandom`/`useLogger`/`useBlake3`）全面迁移为 Effect Module 直调，并从 `packages/std/interfaces/**` 删除这 9 个无参 `use*` 声明，完成 Tier 2 冷三阶段 bit-exact 不动点构建并晋升 `w417-stage3` 为新 `stage0`。

- **Stage0 & Verify**：冷三阶段不动点 `w417-stage2 == w417-stage3`（SHA-256=`993a9eefbe38aff1ddbdcc9389bc6817f77b3533f9a8454efc246d970d9084a4`，`BIN=13,603,984 B` / `12.97 MB`，`Segment __TEXT=13,400,304 B < 13,418,496 B`）；`smoke_stage1.py`（`w417-stage3`）`wall=9.23s max_rss=281MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；7 核心包 `zxc lint --no-comments` 全 `exit=0`；`test-state` 89/89、`test-state-runtime` 22/22、`test-shortcut-lint`、`test-semantic-lint`、`test-standard-resources`（50 stdio/3201 tests）、`test-process-entry`（46/46）、`test-gateway`（83/83）、`test-http`（70/70）与 `loop_policy/cli_test.ts`（2/2）全绿（`iterate/cli_test.ts` 已迁移 3 条全绿，`test-iterate` 既有未改动 `fixtures/list.zx` & `cli_test.ts:140` `ownership-conflict` 与本波无关）；`TIER1_VERIFY=PASS (12/12, 324.7s)`、`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **全仓生产代码直调迁移与单线折叠**：迁移 `compiler`（12 文件）、`genz/workflow/object_exists.zx` 与 `cli`/`package`（26 文件）为 `import fs/child from "std:*"` 直调；在 `genz/analysis/partition/cache/workflow/ops.zx` 与 `cli/standard/fs/ops.zx` 以具名重导出折叠并物理删除 16 个纯 1 行 capability 转发 `.zx` 文件，同步更新所有 `.rx` `<Call>` 目标。
2. **标准库接口收口**：从 `packages/std/interfaces/{child_process,crypto/blake3,fs/capability,http,log,process,random,time}.d.zx` 删除全部 9 个 `export declare hook use*()` 声明；保留 `export declare capability`、`std:random`、`std:log` 与 `useRequest`/`useSignal`/`useDeadline`。
3. **测试体系重构与拒收覆盖**：迁移 `packages/test` 25 个运行时 `.zx` 夹具、2 个 CLI `.ts` 测试、`runtime_e2e_test.ts`、`capability_provider_test.zig` 与 `effect_rows_test.zig` / `capability_hooks_test.zig` / `custom_hooks_and_std_caps_test.zig`（Rules-of-Hooks/逃逸负向断言转由 `zig:mock_*` `.d.zx` 接口承接），并在 `effect_module_direct_test.zig` 补齐 9 个已移除 `std:*` hook 的导入拒收断言。

- **Diff**：`PROD_ZIG +0 -0 (SEED_NET=0)`，`EFF_RX_ZX raw +130/-457 (-327)`，物理删除 16 个冗余 `.zx` 转发文件；全量 130 文件变更。
