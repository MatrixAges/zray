# Wave 491: 自举未引用文本报告与工作区路径批处理及合成调用规范化（`-243L` Zig）

**结论**：将 [unreferenced.zig](../../../packages/compiler/src/zx/modules/unreferenced.zig) 中的文本报告拼接渲染、工作区多集路径批量归一化及报告参数解析迁入 [unreferenced/{format,paths,batch_paths,parse_specs}.zx](../../../packages/compiler/src/zx/modules/unreferenced/entry.rx) 与 `Unreferenced` 门面；在 [prepare.zig](../../../packages/compiler/src/rx/analysis/project/prepare.zig) 将属性字符串转义与 `Dispatch` 动作前缀解析迁入 [synthetic.zx](../../../packages/compiler/src/rx/analysis/project/prepare/invocation/synthetic.zx) 与 `RxPrepareFlow` 并统一四处合成调用注册；在 [app_state.zig](../../../packages/compiler/src/rx/analysis/app_state.zig) 合并四段片段解析编译流程与可选字符串复制辅助，共净减 `243` 行生产 Zig。`zxc-bootstrap` 降至 `12.84 MB`（`-0.02 MB`），`AUDIT=PASS POW=PASS`。

- **Self-Hosting / Perf**: `PROD_ZIG +268/-511`（`NET=-243`, `DEL_FILES=0`, `MAX_SINGLE=-75` `<= 0`, `SEED_NET=0`, `EFF_RX_ZX +140`, `unref=0`）；`STAGE1_SMOKE=PASS`（`wall=10.65s`, `max_rss=331MB`, `bin=12.84MB` <= `13.00MB`）
- **Verify**（基于 `w485-stage3` 编 `w491-stage1`）：`compiler test`（`ReleaseSmall`, `1m16s`）全过；`packages/cli` 构建与单测（`ReleaseSmall`, `1m22s`）全过；`packages/test` `state-tests` **119/119**（含 `s4a`/`s4b2`/`s5a` 基准）、`test-rx-inference` / `test-rx-text` / `test-rx-cli`（CLI `11/11` + Store `16/16` + native `8/8` + disk `9/9` + watch `1/1` + S0–S5c E2E `33/33`）全部通过；`zxc lint packages/compiler/src` 0 错；`npm run test:rules` **49/49**；`REPO_RULES=PASS`；`AUDIT=PASS POW=PASS`

## 核心改动

- **未引用分析批处理与报告渲染自举（`zx/modules/unreferenced/`）**：在 `Unreferenced` 新增 `FormatRequest.TextReport`、`NormalizeBatch` 与 `ParseReportSpecs`，接管报告文本汇总、`mergeFrom` 全量路径批归一化与 `runReports` 的 `scope=path` 参数拆解。
- **合成调用与属性引号转义自举（`rx/analysis/project/prepare/`）**：在 `RxPrepareFlow` 新增 `invocation/synthetic.zx` 处理字符串字面量转义与 `<Dispatch action>` 拆分，并在 `prepare.zig` 抽炼 `appendSyntheticCall` 合并 `__tx`/`__dispatch_`/`__emit_`/`__provider_` 注册及重复错误处理。
- **`app_state.zig` 片段编译归一化**：以 `compileFragment` 与 `dupOpt` 收口 `initialState`、reducer、selector 与 `context` 默认值四段重复解析验证链路，保留原有报错跨度与释放语义。
- **Diff**: `总 Zig 净删行 -243`（`+268/-511`：`app_state.zig -91L`、`prepare.zig -77L`、`unreferenced.zig -75L`），`单文件最大 Zig 净增 -75`，`seed Zig 净变 +0`；零 `--serve` 或 worktree 残留。
