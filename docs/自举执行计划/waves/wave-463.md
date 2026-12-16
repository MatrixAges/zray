# Wave 463: EU-1b-2 — 强制应用构建使用 `.rx` 入口并完成 Batch B 测试迁移（收口 `EU-1`）

**结论**：完成 `[x] EU-1b-2` 并正式收口 `EU-1`：在 [entry.rx](../../../packages/cli/src/cli/compilation/entry.rx) 拦截所有非 `.rx` 入口的应用构建（`$in.settings.native && !$in.settings.library`），返回明确报错 `"application build requires a .rx entrypoint; use a .rx entry or pass --mode lib for .zx libraries"`，同时完整保留 `--mode lib`、单文件生成与 `check`/`verify`/`fpga`/`lint`/`format`；同步完成 Batch B 全部应用测试迁移、CLI 帮助与四国语言文档更新及 3 项负向单测。

- **Build**: 编译器未改动（沿用固定 `w454-stage3`），`packages/cli` 使用 `-Doptimize=ReleaseSmall -Dstage0=w454-stage3` 44s 编译通过，`zxc format --check`/`lint` 全过，`REPO_RULES=PASS`，`AUDIT=PASS`
- **Verify**: `test-semantic-lint`、`test-loop-policy`、`test-zx-import-paths-cli`、`test-backend-publish`、`test-generation-runtime`（3/3）、`test-watch-headers`、`test-watch-recovery`、`test-zx-import-order-cli`（23/23 + runtime）、`test-native-references-targets`、`test-json-enum`、`test-json-integer`、`test-http`、`test-process-stdio`（50/50）、`test-state-runtime`、`test-rx-cli`、`test-rx-watch`（9/9）、`test-build-modes`、`test-library-publish`、`test-standard-cli`、`runtime/json/protocol_test.ts`（28/28）、`process_entry/run_test.ts` 全部已迁移用例（26/26）及 `pnpm run test:rules`（49/49）全绿（`test-iterate-cli:140` 与 `test-iterate-calls-cli` `publish()` 既有 `iteration_value` `ownership-conflict` 属旧基线问题，已补记入 `todos_self_hosted.md`）

## 核心改动

- **CLI 应用入口单一约束与帮助/文档更新（`packages/cli/src/cli/compilation/entry.rx`, `packages/cli/src/arguments/spec/compile_commands.zx`, `packages/website/content/docs/{en,ja,ko,zh}/cli.md`）**：拒绝直接对 `.zx` / `pkg.yaml` 执行默认应用构建并给出迁移指引；保留 `--mode lib` 对 `.zx` 与 `pkg.yaml` 的支持；新增 `cli_help_test.ts` 3 项负向校验。
- **Batch B 应用构建夹具迁至 `.rx`（`packages/test/tests/{collections/iterate*,formatting/zx/imports,incremental/*,language/expressions/loop_policy,modules/import_paths,native/references/targets,plugins/bridge_test,runtime/{http,json,process_entry,stdio},state/runtime_e2e_test,standard/url/api/library_test}`）**：保留全部已有断言、`--mode lib` 及 ZX 源码覆盖，正确处理 `void` 输入/输出形态并同步 `watch/recovery_test.ts` 对 RX 缺失依赖诊断的匹配。
- **Diff**: 29 modified + 1 new wave doc (`wave-463.md`)，生产 Zig `+0` 行，`unref=0`，零 `--serve` 或 worktree 残留。
