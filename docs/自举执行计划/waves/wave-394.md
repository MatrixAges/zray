# Wave 394: H-C1 可配置禁注释 lint 规则与非 genz 核心包注释清零

**结论**：完成 `H-C1`，在 `zxc lint` 与 `pkg.yaml` 中落地可配置禁注释规则（`--no-comments` / `--allow-comments` 与 `lint.no_comments`）及词法级 ZX/RX 注释扫描器（零 `zxc-bootstrap` 体积增量），并清理 `cli`、`compiler`、`core`、`lint`、`std/interfaces` 共 43 个非 `genz` 核心文件全部存量注释；全量验证与门禁通过。

- **Smoke**: `bin=12.99 MB`（`13,620,416 B`，`Segment __TEXT=13,417,811 B`），`wall=9.79s`，`max_rss=280MB`
- **Verify**: `Tier 1 12/12 PASS (621.1s)`, `inspect_test 404/404`, `semantic_lint 6 suites PASS (comments 15/15)`, 6 非 `genz` 包 `zxc lint --no-comments --max-lines 0` 0 注释诊断, `unref 0f/0e`, `REPO_RULES=PASS`, `AUDIT=PASS`

## 核心改动

- **CLI 开关与 `pkg.yaml` 配置解析**：在 `arguments/`、`package/manifest/`（`YamlLint`、`decode/lint.zx`、`write/lint.zx`、`presentation/render.zx`、`same_manifest.zx`）与 `cli/lint/config/resolve.rx` 实现 `--no-comments` / `--allow-comments` 三态覆盖与祖先 `pkg.yaml` `lint.no_comments` 继承。
- **词法级注释扫描与全路径接线**：新增 `packages/lint/src/comments/`（跳过字符串、字符与嵌套 `${...}` 模板字面量中的伪注释，精确识别 ZX `//`/`/* */` 与 RX `<!-- -->`/`{/* */}`），仅通过 [source.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/cli/build/source.zig) 链接入 `zxc` CLI 并贯通单文件、批量、`--semantic` 与 `--workspace` 检查（[formatted.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/cli/src/cli/lint/source/formatted.rx)）。
- **单测与非 `genz` 核心包清零**：补齐 [comments_test.ts](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/semantic_lint/comments_test.ts) 与 `inspect_cases.ts` 用例；清空 `cli`(7)、`compiler`(29)、`core`(3)、`lint`(1)、`std/interfaces`(3) 全部 43 处文件注释并格式化。
- **Diff**: `packages/` 修改 78 个已跟踪文件（`+187 -74`）并新增 `comments/`、`lint/config/`、`comment_diagnostic.zx`、`decode/lint.zx`、`write/lint.zx`、`comments_test.ts`；生产 `.zig` `+31 -3`（净 `+28L`，单文件最大 `+17L` `source.zig`），`SEED_NET=+0`。
