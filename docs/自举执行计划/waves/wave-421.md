# Wave 421 (`H-lint-ssot-2`: Native Workspace & Multi-Manifest Unreferenced Reporting)

**结论**：完成 `H-lint-ssot-2`——在编译器 `unreferenced.zig`、`zxc-bootstrap --report-unreferenced` 与 `zxc lint --workspace/--semantic --report-unreferenced` 及 `zxc report-unreferenced` 实现跨工作区与多清单并集未引用分析的单一事实源；物理 `git rm scripts/report_unreferenced.py`，移除 `audit_wave.py` 的文本猜测与 `check_micro_wrappers`，全仓 7 清单原生实测 `files=0 exports=0`（`reachable=12,975/13,030`）。

- **Stage1 & Verify**：`w421-stage1`（`-Doptimize=ReleaseSmall`）`BIN=12,963,760 B`（`12.36 MB` <= `13,631,488 B`），`Segment __TEXT=12,759,336 B`（`< 13,418,496 B`）；`smoke_stage1.py` `wall=10.14s max_rss=282MB`（`STAGE1_SMOKE=PASS`）；原生 `--report-unreferenced --workspace --fail-on-findings` `manifests=7 files=0 exports=0`；9 核心目录 `zxc lint --no-comments` `exit=0`；`test-semantic-lint`（100/100，含 `unreferenced_test.ts`）+ `test-shortcut-lint`（15/15）全绿（115/115）；`test_repo_rules` `32/32`；`TIER1_VERIFY=PASS (12/12, 620.1s)`；`REPO_RULES=PASS`、`AUDIT=PASS`。

## 核心改动

1. **共享并集分析与报告引擎（`packages/compiler/`）**：扩展 `unreferenced.zig` 支持去重导出、包路径/测试夹具归一化、`Collector.mergeFrom`（跨成员 symlink/root 路径对齐）、`mergeJson`（原始与摘要格式）、JSON/文本汇总输出与 `runReportsCli`；`zxc-bootstrap` 新增 `--report-unreferenced`（支持 `--workspace` / `--manifest` / `--reports` / `--json` / `--out-json` / `--fail-on-findings`）及 `ZXC_UNREFERENCED_ONLY=1` 短路退出。
2. **CLI 工作区/语义与多清单子命令（`packages/cli/`）**：在 `arguments/` 新增 `--fail-on-findings` 并放开 `lint --workspace` / `lint --semantic` 的 `--report-unreferenced`；`main.zig` 接入 `zxc report-unreferenced`；`loop_copy.zig`、`library/analyze.zig` 与 `lint/semantic.zig` 打通成员收集、跨包引用归并、`Store`/`Gateway` 入口记录与 `--fail-on-findings` 退出码。
3. **移除外部脚本并补全 E2E 测试**：物理删除 `scripts/report_unreferenced.py`；删除 `audit_wave.py` `check_unreferenced_new_rxzx` 与 `check_micro_wrappers`，与 `check_repo_rules.py` 一起改为直接调用原生命令；新增 `unreferenced_test.ts`（6 用例）并迁移 `test_repo_rules.py` 用例，勾选 `[x] H-lint-ssot-2`。

- **Diff**：`PROD_ZIG +1131 -46 (NET=+1085, SEED_NET=0)`，`EFF_RX_ZX +14 (eff +16/-2, raw +20/-2 net +18, unref_repo=0f/0e)`，移除 `scripts/report_unreferenced.py`（-414L）及外部启发式检测。
