# Wave 395: H-C2 清零 genz 与接口存量注释并启用全仓零注释硬门禁

**结论**：完成 `H-C2` 与 `H-C` 全项收口，彻底清零 `packages/genz/` 全部 361 个 `.zx`/`.d.zx` 文件（462 处注释）及 [types.d.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/core/interfaces/memory/types.d.zx) 存量注释，在 [check_repo_rules.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/check_repo_rules.py) 启用词法级核心包零注释硬门禁并补齐 [test_repo_rules.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/test_repo_rules.py) 回归单测，勾选 [todos_self_hosted.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_self_hosted.md) `H-C`；全量验证与门禁通过。

- **Smoke**: `bin=12.99 MB`（`13,620,416 B`，`Segment __TEXT=13,417,811 B`，较上波净变化 `0 B`），`wall=8.75s`，`max_rss=279MB`
- **Verify**: `Tier 1 12/12 PASS (433.4s)`, `test_repo_rules 29/29 OK`, 7 核心包 12,563 文件 `zxc lint --no-comments --max-lines 0` 0 注释诊断, `unref 0f/0e`, `REPO_RULES=PASS`, `AUDIT=PASS`

## 核心改动

- **`genz` 与接口存量注释清零**：审阅并清理 `packages/genz/` 36 个内联/章节/伪代码 `//` 文件（含 `store/epoch/` 17 文件与 `uniqueness/`、`growth/` 等）及 325 个 `///` 文档头注释文件，同步清除 `packages/core/interfaces/memory/types.d.zx` 残留注释并全量通过 `zxc fmt --write` 与受保护路径零改动核验（`packages/genz/src/analysis/uniqueness/atomic` 未改动）。
- **词法级零注释全仓硬门禁与单测**：在 `check_repo_rules.py` 新增 `_scan_zx_code_comment`、`find_first_zx_comment`、`find_first_rx_comment` 与 `check_core_no_comments`（覆盖 `cli`/`compiler`/`core`/`genz`/`lint`/`pkgs`/`std` 非测试 `.zx`/`.d.zx`/`.rx`，精准跳过字符串、字节串、字符字面量与嵌套 `${...}` 模板字面量），并在 `test_repo_rules.py` 新增门禁与 `zxc lint --no-comments` 实证用例。
- **Diff**: 清理 `packages/genz/` 361 个文件及 `packages/core/interfaces/memory/types.d.zx`（`raw +1/-463 net -462`），生产 `.zig` `+0 -0`，`SEED_NET=+0`。
