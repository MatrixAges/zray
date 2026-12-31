# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w723-stage3/bin/zxc-bootstrap`（`17,002,384 B` / `16.21 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 867875ad71a4bc84295dae8ab4615d933d9afc53494270aa019370f82bba7233`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-723.md](waves/wave-723.md)：一次性收口 **`[x] DX-130`**、**`[x] DX-107`**、**`[x] DX-109`**、**`[x] DX-124`**、**`[x] DX-129`**、**`[x] DX-127`**、**`[x] DX-108`**、**`[x] DX-93`** 并晋升冷态三阶段 `stage0`（`w723-stage2 == w723-stage3` 逐字节一致 `17,002,384 B`）：单态化增量校验与零拷贝函数表复用将 `main.pkg.yaml` 实装泛型 `writeKeyAt<K>` 的 `smoke_stage1` 从 `15.04s / 1,259 MB` 压回 **`12.10s / 288 MB PASS`**（`-971 MB`、`infer 3531ms`、`norm_vs_w722 +0.0%`）并净删 `monomorphize.zig` 重复 `copy*`；补齐泛型比较/三元推导、12 分支顺序 `yield` + `reduce` 死 `$done` 分叉消除、带 `mut` 原地调用语句丢弃普通返回值（含循环体 `owned ref` 即时释放与删除 `manifest.zx` `touchDigest` 包装壳）、单文件 `Seq` `zxc lint --semantic` 与 `while:`/`=>`/`=`/`return` 条件列表双括号折叠。

## Next Queue

1. **`GS-3`：`packages/compiler` 与 `packages/genz` 手搓容器收编、去重驻留池统一与 `0..3` 参元组/零参叶拆包壳按域瘦身（`plan-724.md`，3 轨并发，`PROD_ZIG == 0`）**：依托已晋升的 `w723-stage3`（零单态化 RSS 尖峰 + `mut` 原地调用直接语句丢弃），分 3 条严格互斥轨道（`compiler/src/zx`、`compiler/src/{rx,backends,inputs,library}`、`genz/src`）收编手搓队列/去重驻留表并简化无外部类型引用的 `0..3` 参叶拆包壳。
2. **`GS-4` → `DX-96..103, DX-105, DX-110, DX-112, DX-125..126, DX-128` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
