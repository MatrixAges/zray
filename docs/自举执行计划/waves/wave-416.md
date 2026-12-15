# Wave 416 (`H-barrel-5`)

**结论**：完成 `H-barrel` 全周期收官——将 6 条 barrel lint 规则在 `zxc lint` 升级为阻断式 `error[barrel]`（exit 1），在 `scripts/check_repo_rules.py` 启用全仓静态硬门禁并补齐单测与用户文档，同步勾选 `[x] H-barrel-5` 与 `[x] H-barrel`。

- **Stage1 & Verify**：`w416-stage1` `BIN=13,603,984 B`（`12.97 MB`，`Segment __TEXT=13,400,667 B < 13,418,496 B`，余量 `17,829 B`）、`smoke_stage1.py` `wall=9.21s max_rss=280MB`（`STAGE1_SMOKE=PASS`）；7 包 `zxc lint --no-comments` 全 `exit=0` 且 `0 barrel_findings`；`test-shortcut-lint` + `test-semantic-lint`（`barrel_test.ts` 全量按 `error[barrel]` / status 1 断言）全绿；`test_repo_rules.py` 32/32 OK；`TIER1_VERIFY=PASS (12/12, 104.0s)`；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **阻断式诊断升级**：将 `packages/cli/src/cli/lint/source.zig` 中全部 6 处 `warning[barrel]:` 升级为 `error[barrel]:` 并在 `run()` 使 `lint` 以失败状态返回（保留 `warning[deep-relative-import]` 非阻断且 `zxc fmt` 保持 exit 0）。
2. **测试与静态仓规门禁**：更新 `packages/test/tests/semantic_lint/barrel_test.ts` 全部违例断言为 `error[barrel]:` + status `1`（新增目录批检失败断言）；在 `scripts/check_repo_rules.py` 新增 `check_core_barrel_rules` 硬门禁及 `scripts/test_repo_rules.py` `test_core_barrel_rules_gate` 单测。
3. **规范与清单收口**：同步 `rules/代码规范.md` 与 `packages/skills/rx/编码约定.md`（修正多来源 `index.zx` 示例并完整说明 6 条规则与豁免边界，零内部路径泄漏）；勾选 `docs/todos_self_hosted.md` `[x] H-barrel-5` 与 `[x] H-barrel`。

- **Diff**：`PROD_ZIG +28 -13 (net +15, cli/lint/source.zig)`，`EFF_RX_ZX +0 (SEED_NET=0)`，`packages/ 3 files changed, 66 insertions(+), 40 deletions(-)`。
