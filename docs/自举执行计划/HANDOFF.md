# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w495-stage3/bin/zxc-bootstrap` (`12.92 MB`, `13,547,536 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `58c47b60b63d7e277981917969d950008e95de885d21d659f6110ca2361db5ba`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 派发）；遵循先做计划再执行、生产 `.rx`/`.zx` 新增 `>= 3,000` 行提交与仅测改动相关模块原则。

## Latest Completed Wave

- [wave-495.md](waves/wave-495.md)：对照 [plan-495.md](plans/plan-495.md) 完成有限类型化 `throw` 语句（`throw error.<Name>` / `throw <err>`）全链路实现、`test-throw` 回归套件（29/29 steps）、`compiler test` 386/386、`cli test`、`test-rx-inference` 与 `test-state` 119/119、三阶段自编译不动点（`stage1 == stage2 == stage3`）及 `STAGE1_SMOKE=PASS`（`11.34s`、`339 MB`、`12.92 MB`），正式晋升 `w495-stage3` 为新 `stage0`，`AUDIT=PASS`、`REPO_RULES=PASS` 与 `test:rules` 49/49 全过。

## Next Queue

1. **`FS-1` 纯 ZX 标准库迁移（优先推进 `std:json` + `std:url` + 编译器/CLI 模块累积 `>= 3,000` 生产 `.rx`/`.zx` 行）**：
    - 基于新 `stage0`（已内置默认命名空间导入与 `throw error.<Name>`/`throw <err>`），按新独立 `plan-496.md` 启动 `std:json` 与 `std:url`（含 IDNA Unicode 静态数据表、IPv4/IPv6、file URL 与 WHATWG 解析/序列化）纯 ZX 迁移，并搭配高内聚编译器/CLI 模块迁移累积满足提交门槛，仅运行直接相关的标准库与编译器测试。
