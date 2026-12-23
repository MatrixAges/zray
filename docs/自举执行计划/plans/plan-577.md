# Plan 577: `TG-4` + `TG-5` 规则与验证脚本去重收口、文档漂移补盲与 PR CI 闭环

> 模式：`--diagnosis-gate`（纯工具脚本、CI 工作流与文档防漂移收口，零新语言语法、免重编 `stage0`、不放宽任何真实质量与性能防线；2 条严格互斥 `--owns` 轨道并行推进）  
> 基线：`b1ea03f49`，pinned `stage0`：`.zig-cache/verification-tmp/w575-stage3/bin/zxc-bootstrap`（`14.27 MB`，SHA-256 `25350856946bb3117006117d49c2c24c66f60fb326f80eb792cbf3c15e902a8d`）  
> 方案依据：[docs/zx_test_and_gate_hygiene_plan.md](../../zx_test_and_gate_hygiene_plan.md) 第二部分 §2.1、§2.2、§2.5、§2.6 及第三部分 `TG-4`、`TG-5`。

## 共享边界与唯一归属清单（`AR-31`）

| 归属目录 / 文件集合                                                                                                                                                                                                                                                             | 唯一归属轨道            | 职责边界                                                                                                                                                                                                                                                                                                                                                                                                                |
| :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :---------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `scripts/check_repo_rules.py`, `skills/codex-executor/scripts/audit_wave.py`, `scripts/verify_tier1.py`, `scripts/smoke_stage1.py`, `scripts/probe_zig_self_hosted.py`, `scripts/test_repo_rules.py`, `scripts/test_verify_scripts.py`, `scripts/test_probe_zig_self_hosted.py` | **Track 577A (`TG-4`)** | 清理两脚本空气卡点与 7 组重复检查（以 `check_repo_rules.py` 为单一事实源），替换虚假 `POW=PASS` 为客观计划/改动判定，修齐 `verify_tier1.py`/`smoke_stage1.py`，瘦身 `test_repo_rules.py` 并消除 `test_probe_zig_self_hosted.py` 纯 mock 自测                                                                                                                                                                            |
| `packages/test/tests/ergonomics/doc_examples_drift_test.ts`, `packages/website/content/docs`, `packages/cli/examples/standalone`, `.github/scripts/verify_standalone.ts`, `.github/workflows/ci-checks.yml`, `package.json`                                                     | **Track 577B (`TG-5`)** | 扩展 `doc_examples_drift_test.ts` 覆盖官网用户文档与依赖型 RX 块（含反例与虚拟模块桩），同步官网过时示例；迁出 `verify_standalone.ts` 夹具至 `packages/cli/examples/standalone/` 并增补 `.rx` + `.state.zx` 验证；新增 `.github/workflows/ci-checks.yml` 闭环 PR CI 单元测试/规则/格式校验（不破坏 `build.generated.yml`）；扩展 `package.json` `format:zray:check` 覆盖 `packages/std/src` 与 `packages/test` 合法夹具 |

## 严格互斥并发轨道与待办清单

### Track 577A (`TG-4`)：规则与验证脚本去重收口及脚手架测试瘦身

- **OWNS**: `scripts/check_repo_rules.py`, `skills/codex-executor/scripts/audit_wave.py`, `scripts/verify_tier1.py`, `scripts/smoke_stage1.py`, `scripts/probe_zig_self_hosted.py`, `scripts/test_repo_rules.py`, `scripts/test_verify_scripts.py`, `scripts/test_probe_zig_self_hosted.py`
- [x] 清理 `check_repo_rules.py` 与 `audit_wave.py` 中不存在的 `PROTECTED_PATHS`（`packages/genz/src/analysis/uniqueness/atomic`）、过期 `MONOLITH_FILES`（`analyzer.zig`/`parser.zig`）与退役 `.store.rx` 统计
- [x] 将 7 组重复逻辑（`commit_fn`、`op_switch`、`entries.zig`、`seed`、`git diff --check`、`extra_worktrees`、残留 `serve`/`zig` 进程、`report-unreferenced`）收口至 `check_repo_rules.py` 单一实现并由 `audit_wave.py` 直接复用；将虚假 `POW=PASS` 改为客观 `PLAN=OK` + 改动净统计；对 Zig/TS 规则扫描剥离注释/字符串避免单行误报或绕过
- [x] 修复 `verify_tier1.py`（统一 `cli build`/`cli test` 为 `ReleaseSafe`、移除无效 `ZXC` 注入、将 `watch_test` 超时升至 `300s`）与 `smoke_stage1.py`（`--allow-perf-regression` 触发超限时输出 `STAGE1_SMOKE=WARN` 而非 `PASS`，支持显式清单路径优先，保持 `1200MB / 12.0s` 默认红线不变）
- [x] 在 `test_verify_scripts.py` 补全 `_parse_time_l_rss_mb` 与超限拦截/降级测试；精简 `test_repo_rules.py` 删除与 `packages/test/tests/semantic_lint/` 重叠的 800 余行重复用例；将 `test_probe_zig_self_hosted.py` 改为纯参数单元 + 真实 `zig build-obj -fno-llvm -target x86_64-linux` 冒烟

### Track 577B (`TG-5`)：文档防漂移补盲、独立夹具迁移与 PR CI 闭环

- **OWNS**: `packages/test/tests/ergonomics/doc_examples_drift_test.ts`, `packages/website/content/docs`, `packages/cli/examples/standalone`, `.github/scripts/verify_standalone.ts`, `.github/workflows/ci-checks.yml`, `package.json`, `rules/RX开发约定.md`, `docs/rx_design_doc.md`
- [x] 扩展 `doc_examples_drift_test.ts` 纳入 `packages/website/content/docs/` 全部语种文档，并为含 `<Call>`/`<Type>`/`<State>`/`<Provider>` 引用的 RX 代码块组装最小虚拟模块桩真实运行 `zxc check`/`lint`/`format --check` 及反例验证，同步官网 28 份与 `rules/RX开发约定.md`/`docs/rx_design_doc.md` 8 处漂移示例（69 正例 + 2 反例全绿）
- [x] 将 `.github/scripts/verify_standalone.ts` 依赖的示例迁出 `docs/2026-10-03/` 至 `packages/cli/examples/standalone/`（含 `quote.rx`、`digest.{rx,zx}`、`native/` 及新增 `state_app/` `.rx` + `.state.zx` 多文件应用夹具），并全部实编实跑通过
- [x] 新增 `.github/workflows/ci-checks.yml` 在 PR / 手动触发时执行核心单元测试（`packages/simd`、`packages/compiler`、`packages/cli`）、`check_repo_rules.py`、`test:rules`、`doc_examples_drift_test.ts` 与 `format:check`（保持 `build.generated.yml` 与 `tsflows/build.ts` 零漂移）
- [x] 扩展 `package.json` `format:zray:check`（与 `format:zray`）纳入 `packages/std/src`、`packages/cli/examples/standalone` 与 `packages/test` 76 个合法测试夹具并确认全绿

## 主控串行验收清单

- [x] 运行 `pnpm run test:rules` (45/45)、`python3 scripts/check_repo_rules.py --report-unreferenced-bin "$S0"`、`python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin "$S0"`、`python3 scripts/verify_tier1.py --dry-run` 全绿
- [x] 运行 `node packages/test/tests/ergonomics/doc_examples_drift_test.ts packages/cli/zig-out/bin/zxc .` (69 正 + 2 反，官网 4 语种各 8 例) 与 `pnpm run format:check` 全绿
- [x] 使用当前 `zxc` 实测验证 `packages/cli/examples/standalone/` 全部 4 个应用（`quote`、`digest`、`native_math`、`state_app`）编译运行输出完全一致
- [x] 勾选 `docs/todos_self_hosted.md` `[x] TG-4`、`[x] TG-5` 与总项 `[x] TG-1..5`（严禁波次编号），收口并提交推送
