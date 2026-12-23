# Plan 581: `BT-1`（8 条语义与性能防踩坑 `zxc lint` 规则 + 试点清洗）与 `BT-3`（可复现基准 JSON 回执与防漂移渲染）

> 模式：`--diagnosis-gate`（纯工具链 Lint 规则与基准回执脚本，零新语法、免重编 `stage0`，生产 `.zig` 仅做薄接口接线零删行）  
> 基线：`107cef07d`，pinned `stage0`：`.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap`（`14.28 MB`，SHA-256 `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`）  
> 方案依据：[docs/blood_as_teacher.md](../../blood_as_teacher.md) §4（`BT-1`、`BT-3`）。

## 共享辅助与唯一归属清单（`AR-31`）

| 归属目录 / 文件集合                                                                                                                               | 唯一归属轨道                                  | 职责边界                                                                                                                                                                                                                                                                                                                                   |
| :------------------------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `packages/lint/src/semantic/pitfalls`, `packages/lint/src/facade/cli.rx`, `packages/lint/src/facade/cli_model.zx`, `packages/lint/src/source.zig` | **Track 581A (`BT-1` 8 条规则核心与 Facade)** | 实现 7 条源码 AST 规则（`loop-transient-buffer`、`remove-front-in-loop`、`silent-try-discard`、`swappable-str-params`、`redundant-check-before-match`、`assertless-test`、`unchecked-hash-mul`）与 1 条语义 IR 规则（`discarded-allocating-call`），经 `lint_cli_facade` 暴露 `collectPitfallSourceHints` 与 `collectPitfallSemanticHints` |
| `packages/cli/src/cli/shortcuts.zig`, `packages/cli/src/cli/lint/source.zig`, `packages/cli/src/cli/loop_copy.zig`                                | **Track 581B (`BT-1` CLI 接线)**              | 在 `shortcuts.zig` 新增 `reportPitfallFile`/`reportPitfallTable`（`warning[pitfall]`），接入 `zxc lint`、`zxc lint --semantic` 与 `zxc check --warn-shortcuts`                                                                                                                                                                             |
| `packages/test/build/semantic_lint.zig`, `packages/test/tests/semantic_lint/pitfalls_test.ts`                                                     | **Track 581C (`BT-1` E2E 正反例测试)**        | 在 `test-semantic-lint` 注册 `pitfalls_test.ts`，覆盖全部 8 条规则的正例触发与豁免反例                                                                                                                                                                                                                                                     |
| `benchmarks`, `scripts/bench_receipts.py`, `scripts/test_bench_receipts.py`                                                                       | **Track 581D (`BT-3` 基准回执与渲染器)**      | 落地 `benchmarks/receipts/*.json`（Schema v1）、`benchmarks/README.md`（`<!-- bench:begin/end -->` 渲染区）、`scripts/bench_receipts.py`（schema/隐私扫描/陈旧度检查/确定性渲染与防漂移校验）与 `scripts/test_bench_receipts.py` 单测                                                                                                      |

## 严格互斥并发轨道与待办清单

### Phase A：4 轨并行落地（`BT-1` 规则/接线/测试 + `BT-3` 基准回执与单测）

#### Track 581A (`BT-1`)：8 条规则实现与 `lint_cli_facade` 暴露

- **OWNS**: `packages/lint/src/semantic/pitfalls`, `packages/lint/src/facade/cli.rx`, `packages/lint/src/facade/cli_model.zx`, `packages/lint/src/source.zig`
- [x] 在 `packages/lint/src/semantic/pitfalls/source/` 实现 7 条 AST 级规则（`loop-transient-buffer`、`remove-front-in-loop`、`silent-try-discard`、`swappable-str-params`、`redundant-check-before-match`、`assertless-test`、`unchecked-hash-mul`）与 `entry.rx`
- [x] 在 `packages/lint/src/semantic/pitfalls/semantic/` 实现 `discarded-allocating-call`（识别纯函数/方法返回的 `List`/`Map`/`Set`/`string` 在未使用常量绑定或 `StatementKind.Evaluate` 中被丢弃，天然放行 `void` 与纯标量）
- [x] 在 `facade/cli.{rx,model}` 与 `packages/lint/src/source.zig` 暴露 `collectPitfallSourceHints` 与 `collectPitfallSemanticHints`

#### Track 581B (`BT-1`)：CLI 接线

- **OWNS**: `packages/cli/src/cli/shortcuts.zig`, `packages/cli/src/cli/lint/source.zig`, `packages/cli/src/cli/loop_copy.zig`
- [x] 新增 `reportPitfallFile` / `reportPitfallTable` 并接入 `zxc lint`、`zxc lint --semantic` 与 `zxc check --warn-shortcuts`（`warning[pitfall]`）

#### Track 581C (`BT-1`)：`packages/test/tests/semantic_lint/pitfalls_test.ts`

- **OWNS**: `packages/test/build/semantic_lint.zig`, `packages/test/tests/semantic_lint/pitfalls_test.ts`
- [x] 注册并实现覆盖全部 8 条规则正反例与豁免条件的 E2E CLI 测试（31/31 全绿）

#### Track 581D (`BT-3`)：基准 JSON 回执 Schema v1、隐私扫描与 Markdown 渲染

- **OWNS**: `benchmarks`, `scripts/bench_receipts.py`, `scripts/test_bench_receipts.py`
- [x] 落地 `benchmarks/receipts/{bootstrap_stage1,blood_bvr_baseline}.json`、`benchmarks/README.md`、`scripts/bench_receipts.py`（`--validate`/`--privacy-check`/`--render`/`--check`/`--mark-stale`）与 `scripts/test_bench_receipts.py` 完整单元测试（8/8 全绿）

### Phase B：试点清洗与验收

- [x] 用新编译的 `zxc lint` 在 `packages/std/src` 与 `packages/lint/src` 试点扫描全部 `warning[pitfall]`，清洗 Dragonbox 固定点除法（要求 `^` 且奇数常量 `>= 0x0100_0000`）与 `const [_, x] = try ...` 显式可选回退误报至 `PILOT_PITFALLS=0`
- [x] 运行 `packages/compiler`/`packages/cli` 单测、`test-semantic-lint`（含 `pitfalls_test.ts` 31/31）、`python3 scripts/bench_receipts.py --validate --privacy-check --check`、`pnpm run test:rules` (53/53)、`pnpm run format:check`、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`，勾选 `[x] BT-1`、`[x] BT-3` 并提交推送
