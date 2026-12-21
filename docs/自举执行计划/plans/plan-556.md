# Plan 556: `BP-2`–`BP-5` 全仓 67 项内建/扩展属性 `snake_case` 迁移、撤旧锁死与终局 `stage0` 晋升

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `BP-2`、`BP-3`、`BP-4`、`BP-5` · 方案：[docs/zx_builtin_properties_snake_case_plan.md](../../zx_builtin_properties_snake_case_plan.md)
> 前置：`BP-1` `[x]`（已晋升双名兼容过渡 `stage0` `.zig-cache/verification-tmp/w555-stage3/bin/zxc-bootstrap`）
> 门禁：`--diagnosis-gate`（纯命名统一与测试/文档同步，零手写生产 Zig 迁移、`op_switch <= 0`、`ptrCast <= 0`、`entries <= 0`、`unref_repo == 0f/0e`）；验收终局三阶段逐字节不动点（`w556-stage1 == w556-stage2 == w556-stage3`）、空闲隔离连续 3 次 `smoke_stage1.py <= 11.4s`（`<= 12.0s / <= 1200 MB`）、全量回归（15 组 `packages/test` + `shortcut_lint_test` + `compiler zig build test` + `doc_examples_drift_test` + `test_repo_rules.py` + `verify_tier1.py`）与全仓 `zxc lint` 零告警。

## 一、确定性迁移脚本与防误伤试点

- [x] 在会话 scratch 目录编写确定性词法级迁移脚本 `migrate_bp2.py`（严格遵守 4 条防误伤规则：跳过行/块注释与普通字符串、递归处理模板字面量 `${...}`、跳过紧跟 `(` 的方法/函数调用、RX 文件仅改写 XML 标签内 `{...}` 表达式块并跳过静态引号属性与 XML 注释；全仓生产 `.zx`/`.rx` 已预扫确认零同名驼峰用户对象字段）
- [x] **小范围试点 `packages/core`（78 文件）**：对 `packages/core` 运行脚本，人工核对 `git diff` 零误伤，跑通两轮 `zxc format --write` 幂等与 `zxc lint packages/core/src` 零告警后再全仓扩面

## 二、`BP-2` 全仓 `.zx`/`.rx` 源码迁移 + 编译器/Lint 诊断文案（3 轨严格互斥并发，`Model="Gemini Helium (High)"`, `Workspace="inherit"`）

- [x] **Track A（OWNS: `packages/core/**`, `packages/lint/**`, `packages/pkgs/**`, `packages/std/**`）**
    - 迁移 `packages/{core,lint,pkgs,std}` 全部 `.zx`/`.rx` 源码（753 文件），同步将 `packages/lint/src/syntax/style/shortcut/{const,std_call}.zx` 提示文案切为 `snake_case`（保持被检测方法名 `isNil`/`isFinite`/`trimStart` 等不变）
    - 对全部已改文件执行 `zxc format --write <路径>` 与 `zxc lint <路径>` 确认 90 列换行收敛且零告警
- [x] **Track B（OWNS: `packages/genz/**`, `packages/cli/**`）**
    - 迁移 `packages/{genz,cli}` 全部 `.zx`/`.rx` 源码（2,070 文件），严禁修改 `packages/genz` 发射给 Zig 的原生字符串名（`@tagName`、`@byteSwap`、`@bitReverse`、`std.math.isFinite`、`std.math.isPowerOfTwo`）
    - 对全部已改文件执行 `zxc format --write <路径>` 与 `zxc lint <路径>` 确认零告警
- [x] **Track C（OWNS: `packages/compiler/**`）**
    - 迁移 `packages/compiler` 全部 `.zx`/`.rx` 源码（2,569 文件，跳过 `normalize_name.zx` 供 `BP-4` 统一移除），同步切换 `rx/analysis/state_hooks/ast_lower/{hit_or_init,memo_stmt,memo_unkeyed,memo_unkeyed_deps,mru_touch}.zx` 合成 `field` 为 `"is_null"` / `"is_not_null"`，并将 `zx/analysis/analyzer/expressions/projections/builtin/const.zx` 报错文案切为 `snake_case`
    - 对全部已改文件执行 `zxc format --write <路径>` 与 `zxc lint <路径>` 确认零告警

## 三、`BP-3` 测试、基准、脚本与规范/用户文档同步迁移（2 轨严格互斥并发，`Model="Gemini Helium (High)"`, `Workspace="inherit"`）

- [x] **Track D（OWNS: `packages/test/**`, `skills/simd-json-benchmark/**`, `skills/simd-toolchain-benchmark/**`, `scripts/test_repo_rules.py`）**
    - 迁移 `packages/test/` 全部 `.zx`/`.rx` 夹具（37 文件）与测试代码（93 文件，含 `builtin_properties_test.zig` 与 `shortcut_lint_test.zig` 断言同步切换至 `snake_case`），同步更新 `skills/simd-{json,toolchain}-benchmark/` 与 `scripts/test_repo_rules.py:341`
    - 运行 `node scripts/format.mjs`、`zig ast-check` 与 `zxc format --write` 确保全部测试夹具与 Zig 测试格式合规
- [x] **Track E（OWNS: `rules/代码规范.md`, `rules/定时巡检与瓶颈分析规范.md`, `docs/zx_design_doc.md`, `docs/rx_design_doc.md`, `docs/zx_ergonomics_and_builtin_properties_plan.md`, `packages/skills/**`, `packages/website/**`）**
    - 将活跃规范、设计文档、用户技能文档与站点文档中的旧驼峰扩展属性统一更新为 `snake_case`（保持带括号方法调用不变），并在 `docs/zx_ergonomics_and_builtin_properties_plan.md` 顶部补充简短迁移说明（不重写历史正文）

## 四、`BP-4` 下线旧驼峰兼容分支与锁死报错 + `BP-5` 终局三阶段不动点与全量验收

- [x] 全仓扫描非历史归档目录确认 67 项旧驼峰扩展属性残留 `== 0`（补清 `packages/compiler/tests/language/lexical_test.zig` 与 `packages/compiler/src/zx/frontend/lexer/generate_keywords.py` 最后 2 处）
- [x] 移除 `packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/normalize_name.zx` 及 ZX/RX 全部 10 处旧驼峰兼容调用点，并在 `packages/test/tests/ergonomics/builtin_properties_test.zig` 补充负向测试锁定全部 9 大类代表性旧驼峰名（21 条 ZX + 2 条 RX）必报错
- [x] 串行清缓存执行终局三阶段自编译不动点（`w556-stage2 == w556-stage3 = 5e340799...`，`14,266,608 B` / `13.61 MB`，`ReleaseSmall`），刷新 `packages/cli/zig-out/bin/zxc` 并晋升终局 `stage0`（更新 `.cleanup-keep` 并清理过渡产物）
- [x] 跑通全量回归：16 组 `packages/test`（516/516 全绿，修复 `shortcut_lint_test.zig` 漏按文件归属过滤导入 stdlib 函数的存量缺陷）+ `packages/compiler zig build test -j2 -Dgenerated-partitions=0` + `packages/pkgs build` + `packages/cli test` + `store_paths_test` (16/16) + `watch_test` (1/1) + `doc_examples_drift_test.ts` (28/28) + `scripts/test_repo_rules.py` (33/33) + `format.mjs --check` 全绿
- [x] 空闲隔离连续 3 次运行 `smoke_stage1.py --bin .zig-cache/verification-tmp/w556-stage3/bin/zxc-bootstrap --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0` 验证稳态 `11.03s / 11.02s / 11.02s`（均值 `11.02s`，峰值 RSS `427–428 MB`）
- [x] 通过 `check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin ...`（`AUDIT=PASS POW=PASS`, `unref_repo=0f/0e`），勾选 `todos_self_hosted.md` `BP-2`–`BP-5` 与 `BP-1..5` `[x]`，更新 `plan-556.md`、`wave-556.md`、`HANDOFF.md` 并全量提交推送
