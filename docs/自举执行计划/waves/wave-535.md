# Wave 535 — `FS-2b` 系统级内存/原子语言特性与 `w535-stage3` 晋升

结论：完整落地 `FS-2b`（`Atomic<T>`、`MemoryOrder`、`AlignedSlice<T, Align>`、`PageRegion`、`spinLoopHint`），通过三阶段不动点晋升 `w535-stage3` 并勾选完成 `FS-2b`（解锁 `FS-4` 轨 1 前置条件）。

- **指标**：`stage1 == stage2 == stage3`（SHA-256 `3ae29751eed166c08ed7e1386b0760e6b91f9c638b6f143de385db53150e1f3d`）· `12.75 MB`（`13,372,496 B`，余 `0.25 MB`）· 稳态冒烟 `11.31–11.35s / 417–419 MB`（首跑冷抖动 `12.40s`）· 隔离全冷 `copy_bytes.rx --no-cache` 基线 `13.84s / 419.4 MB / 518 KB`
- **Core 与 Genz AST**：新增 `TypeTable.Kind.{Atomic=13, AlignedSlice=14, PageRegion=15}`、`ExpressionKind.SystemOp=39` / `SystemOpKind(0..16)` 与误差效果；新增 Zig 内建 `AtomicLoad`/`AtomicStore`/`AtomicRmw`/`CmpxchgWeak`/`CmpxchgStrong`/`PtrFromInt` 及 `ExpressionsKind.AlignedConstSlice`（`[]align(N) const T`）。
- **编译器语义与安全**：落地内建 `MemoryOrder`（含遮蔽检测与去重）、`Atomic<T>` 内存序合法性矩阵、纯函数与 RX `<State>` reducer/updater 禁令、`PageRegion` 仿射生命周期（防 use-after-release、双释放、`copy` 与任务捕获）、规范化 IR、缓存/指纹与 `napi` 穷举分支。
- **Genz 代码生成与修复**：条件生成结构化 `zx.PageRegion` 运行时（`std.heap.PageAllocator.map/unmap`），修复 `emit_map`/`emit_commit`/`emit_release` 语句序、`special.zx` `borrowed_input`（迁至 `traversal/enter.zx`），并在 `alias_borrowed`/`alias_candidate`/`publish_binding` 打通 `Atomic<T>` 跨作用域与多变量循环捕获零拷贝指针别名。
- **验证与门禁**：`test-fs2b` 10/10（含 4 线程 `Atomic<u32>` 竞争 `40000`）、`test-ergonomics`、`test-ownership-contracts`、`test-standard-resources`（HTTP 70/70、stdio 50/50）、`test-toolchain` 8/8、`compiler`/`pkgs`/`cli`、`unref=0`（`13394` 文件）、`format.mjs --check`、`REPO_RULES=PASS` 与 `AUDIT=PASS`（`--diagnosis-gate`）。
- **Plan**：[plan-535.md](../plans/plan-535.md) · **Diff**：`EFF_RX_ZX=+2405`（`SEED_NET=+0`, `extra_wt=0`, `serve_procs=0`, `zig_procs=0`）
