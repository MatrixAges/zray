# Wave 461: EU-1a — `pkg.yaml` `entry` 收口 `.rx` 与移除 `main.zx` 包装特例

**结论**：完成 `[x] EU-1a`：将 `pkg.yaml` 的 `entry` 校验严格收口为仅接受 `.rx`（含 `.gateway.rx`/`.entry.rx`）并给出迁移至 `exports` 的明确提示，同步删除冗余 `zx_extension` 导出、移除 `policy.zig` 中 `main.zx` 微包装豁免，并更新 `pkg init` 帮助、用户/内部文档、`test_repo_rules.py` 及 `27` 份测试夹具；`15` 组关联测试套件、`library_test.ts` 前 `3` 组 `924` 条 URL 用例与 `49/49` 规则测试全部通过，编译器核心未改动（继续沿用固定 `w454-stage3`）。

- **Build / Smoke**: 沿用已验证固定 `w454-stage3`（`wall=9.87s`, `max_rss=335MB`, `bin=12.81MB`），`packages/cli` 使用 `-Doptimize=ReleaseSmall -Dstage0=w454-stage3` 一次编译通过，`unref=0`
- **Verify**: `test-package-manifest`、`test-package-install`、`test-native-packages`、`test-configuration-formatting`（`142/142`）、`test-semantic-lint`（全通过）、`test-compiled-packages`（`4+1+9`）、`test-library-{publish,entry,native-publish,rx-boundary,barrel}`、`test-process-stdio`（`50/50`）、`test-state-runtime`、`test-standard-cli`（`30/30`）、`test-rx-cli`（`16/16 + 11` 场景 + `9/9`）、`library_test.ts`（`can_parse 896 + domain_to_ascii 14 + domain_to_unicode 14` 通过）、`pnpm run test:rules`（`49/49`）、`REPO_RULES=PASS`、`AUDIT=PASS`（4 项既有基线测试夹具问题已登记于 `todos_self_hosted.md`）

## 核心改动

- **`pkg.yaml` `entry` 收口与 lint 清理（`packages/cli/src/package/{workspace/const.zx,workspace/paths/extension.zx,manifest/decode/const.zx}`, `arguments/spec/tool_commands.zx`, `cli/lint/policy.zig`）**：`extension.zx` 仅认 `.rx`、删除 `zx_extension`、更新 `bad_entry` 与 `--entry` 示例；移除 `policy.zig` `main.zx` 微包装豁免。
- **测试与文档同步（`packages/test/tests/{package_manifest,package_install,package_native,formatting/configuration,library_publish,compiled_packages,semantic_lint,standard/url/api,state}/*`, `scripts/test_repo_rules.py`, `packages/{cli,compiler}/README.md`, `packages/skills/rx/编码约定.md`, `rules/RX开发约定.md`）**：纯 `.zx` 库改用 `exports`，补充 `.zx` 作为 `entry` 及 `main.zx` 单调用转发的负向测试。
- **Diff**: 37 modified，生产 Zig `-1` 行（`unref=0`），零 `@ptrCast`、零 `--serve` 或 worktree 残留。
