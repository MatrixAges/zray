# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w729-stage3/bin/zxc-bootstrap`（`16,985,984 B` / `16.20 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 33f0544a586899d184123f2da1d39dc015819c07fb8832f192a5ca8c603b502f`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-729.md](waves/wave-729.md)：收口 **`[x] DX-110`**、**`[x] DX-126`** 与 **`[x] DX-102`** 并晋升三阶段逐字节一致 `w729-stage3`（`PROD_ZIG = +0/-0`，`smoke_stage1` `12.22s / 292 MB PASS`）：在前端 `coerce` 落地零分配显式栈定长数组无符号窄化静态区间证明器并清零 `kit`、`std:bitset` 与 `genz/owned_ref` 静默 `.try_u*.or_zero`，打通 `createState<S>` 结构体与 `mut S` 列表下标原地写的 `typ_*`/`val_*` 边界转换（`test-state-runtime 38/38`），并将 `packages/test/build/` 110 个文件 144 处 `b.addTest` 统一对齐 `consolidate` `.strip`（7 清单 `unref == 0`）。

## Next Queue

1. **`DX-137` + `DX-138` 前端有界 `loop` 归纳变量区间传播、`chunk_at` 去重与 `store_boxed` 原地 `mut` 收敛批次（`plan-730.md`）**：并行在前端 `prove_unsigned_narrow` 补齐单调有界 `loop` 归纳变量上界传播、消除 `std:bitset` 热循环多余 `integers.narrow*` 检查并收敛 `minU64`/`typeCap` 与 `chunk_at.zx` 重复定义（`DX-137`），以及将 `genz/src/analysis/state/store_boxed.zx` 升级为原地 `mut` 累积免去循环 `concat`/临时拼接切片（`DX-138`）。
2. **`DX-97, DX-100, DX-128` → `DX-86(2), DX-84` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
