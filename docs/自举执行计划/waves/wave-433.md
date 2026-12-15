# Wave 433 (`S6c-2`: 移除旧 Store 用户侧语法与前端/测试强校验 `<State>`)

**结论**：完成 `S6c-2`——从编译器与 CLI 前端彻底移除 `<Store>`、`.store.rx`、`$store`、`setter=` 与 ZX `{ $store }` 参数语法，全量改写单测验证移除拒绝与 `<State>` 正向行为，并同步修复 `rx-tests` 跨模块零执行缺陷及 `project.zig` 签名解析 OOM 泄漏。

- **Stage1 & Verify**：`w433-stage1`（`-Doptimize=ReleaseSmall`）`bin=12.77 MB` (`13,390,592 B <= 13,631,488 B`)，`Segment __TEXT=13,185,137 B < 13,418,496 B`；`smoke_stage1.py` `wall=9.66s max_rss=334MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；`verify_tier1.py` `12/12 PASS`（`240.7s`）；`compiler test` / `cli test`、`test-rx-text` `91/91`、`test-xml-expression` `15/15`、`test-rx-inference` `128/128`（0 泄漏）、`test-rx-attributes` & `test-rx-attribute-runtime`（`6+55`）、`test-rx-value-policy`（`3/3 + 35/35`）、`test-rx-formatting`（`52/52 + 1/1`）、`test-library-rx-compiled` `17/17`、`test-semantic-lint`、`test-rx-store-paths` `16/16`、`test-state` `119/119`、`test-state-runtime` `33/33`、`test:rules` `44/44` 全通（`test-rx-parallel-inference` 修复 4 项并发写校验并达 `105/106`，仅余存量 `owned_input` OOM 双释放已记入 `todos_self_hosted.md`）；`format:check` `exit=0`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## 核心改动

1. **移除用户侧旧 Store 语法与 Schema（`packages/compiler/src/{zx/frontend/parser/header/signature.zx,rx/}`）**：ZX 函数头拒绝 `{ $store }` 参数；RX 文件准入对 `.store.rx` 返回 `.store.rx has been removed; use .state.zx with createState and <State>`，移除 `<Store>` 元素、`setter` 属性、`$store` 路径前缀与 `rx/features/store/schema/` 12 文件（保留内部 IR/表与初始化构造路径）；修复 `rx/analysis/project.zig` `AppStateResolver` 临时缓冲在 OOM 下的泄漏。
2. **CLI 策略与提示收敛（`packages/cli/src/{cli/lint/policy.zig,package/command/const.zx}`）**：`lint/policy.zig` 移除 `.store` 后缀准入并更新合法后缀提示，包命令模板常量改用 `state.state.zx`。
3. **修复 `rx-tests` 真实执行并更新全套测试（`packages/test/{build.zig,tests/}`）**：将 `rx-inference`/`xml-expression`/`rx-text` 改为直连 `b.addTest` 恢复真实测试执行（其余聚合器待办已登记 `todos_self_hosted.md`），重写 `compiler/tests/` 及 `packages/test/tests/`（`rx/text`、`rx/attributes`、`rx/value_policy`、`rx/inference/{store,parallel}`、`formatting/rx`、`library_publish`、`semantic_lint`、`state/`）断言，统一校验旧语法拒绝与 `.state.zx` 正向行为。

- **Diff**：`PROD_ZIG +18 -262 NET=-244 (SEED_NET=+0)`，`EFF_RX_ZX -39 (eff +8/-47, raw +21/-737 net -716, new_files=0, deleted_rx=1)`。
