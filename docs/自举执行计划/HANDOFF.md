# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w727-stage3/bin/zxc-bootstrap`（`16,920,304 B` / `16.14 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 5ad088ad9efaf63096bf2017b121f4a02c2f71ae480c55443fea85987c0b37d4`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-727.md](waves/wave-727.md)：收口 **`[x] DX-98`**、**`[x] DX-101`**、**`[x] DX-99`** 与 **`[x] DX-105`** 并晋升三阶段逐字节一致 `w727-stage3`（`PROD_ZIG = +0/-0`，`16,920,304 B` / `16.14 MiB` 较 `w726` 净减 `-16,416 B` / 较 `w725` 净减 `-32,832 B`）：修复 `FixedArray.toArray().slice(...)` 在 `state_active` 下的列表表示并移除两处 `bufContains`，根除跨 `--cache-dir` 生成 `.d.zx` 路径引起的 `mod_<hash>` 漂移（双独立缓存目录 `main`/`execution`/`io`/`host` 的 `functions.zig` 与 `zxc-bootstrap` 100% 逐字节一致），消除 `rx/analysis/context` `<Provider>` 扫描高频 `copy(...)`，并在 `core/type_table` 导出共享 `childSlice` 与 `isUnary`（`smoke_stage1` `12.14s / 296 MB PASS`、`test-cz1`/`test-state`/`test-lg2` 全绿、7 清单 `unref == 0`）。

## Next Queue

1. **`DX-135` + `DX-136` + `DX-96` + `DX-103` 纯 RX/ZX 编译器、代码生成与 Lint 优化批次（`plan-728.md`）**：3 轨严格互斥并发在 `genz` 融合不逃逸只读 `FixedArray.toArray().slice(...)` / `.includes(...)` 零分配栈借用 `&arr[a..b]`（`DX-135`，回压 `toArray` Arena 分配）、收敛剩余 4 份 `bufContains` 与 3 处遗漏 `isUnary`/`childSlice`（`DX-136`）、补齐 RX 类型推断冲突具体类型与缺失字段名诊断（`DX-96`）、以及收口 `zxc lint` `call-site-type-args` 对内建 State/Hooks 的导入来源校验（`DX-103`）。
2. **`DX-110, DX-126, DX-102, DX-97, DX-100, DX-128, DX-84, DX-86(2)` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
