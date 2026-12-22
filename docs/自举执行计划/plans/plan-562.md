# Plan 562: 编译器关键缺陷修复波 — 修复 `TypeMerge` 哈希查找漏命中与 `DX-21` 顺序状态更新栈溢出

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-21` + 阻塞 `SH-0`/`SH-2` 自编译的 `TypeMerge` 潜在缺陷
> 前置：`Wave 561` (`379f2fab1`) 已提交推送，当前固定 `stage0`：`.zig-cache/verification-tmp/w561-stage3/bin/zxc-bootstrap`（SHA-256 `d7309b40...`，`13.81 MB`，空闲 3× `smoke_stage1.py` 均值 `10.98s`）。
> 门禁：`--diagnosis-gate`（纯编译器与分析缺陷修复 + 回归测试，严禁夹带 Zig→RX/ZX 业务迁移；要求三阶段逐字节不动点、空闲隔离 3× `smoke_stage1.py` 稳态 `<= 11.4s` / `<= 1200 MB`、`REPO_RULES=PASS`、`AUDIT=PASS`、全套测试全绿）。
> 并发策略：两个完全互斥的 `--owns` 轨道并行推进（子代理统一使用 `Model="Gemini Helium (High)"`、`Workspace="inherit"`，严禁子代理运行 `zig build`），随后由主控串行跑通三阶段自编译、全量验证、固定 `w562-stage3` 作为新 `stage0` 并提交推送（为下一波 `SH-0` + `SH-2` 彻底扫清 `stage0` 障碍）。

---

## 一、并发实现轨道（严格互斥 `--owns`）

- [x] **主控前置修复：`TypeMerge` 前向引用路径 `hash: 0` 去重失效缺陷**
    - **OWNS**: `packages/compiler/src/zx/analysis/semantic/merging/append_step.zx`, `packages/compiler/src/zx/analysis/semantic/types/lookup/find.zx`
    - 根因：`append_step.zx:71` 在存在前向类型引用（`hasForward`）时硬编码 `hash: 0` 调用 `structural(...)`；`lookup/find.zx:44` 将非空 `0` 直接传入 `hash_index/find.zx`，当 `base_count >= 64` 时 100% 漏过已有结构类型并插入重复 `TypeId`，导致大跨模块 RX 流（如 `EmitState`）报伪 `type_mismatch: input uses require different concrete types`。
    - 改法：`append_step.zx:71` 改为 `hash: null`，`lookup/find.zx:44` 增加 `in.hash.is_not_zero` 防御，未提供有效哈希时统一计算 `hash(expected)`。

- [x] **Track A（`DX-21` 唯一性分析三大递归遍历改为显式迭代工作栈）**
    - **OWNS**: `packages/genz/src/analysis/uniqueness/function/levels/visit_levels.zx`, `packages/genz/src/analysis/uniqueness/function/levels/visit_tracked.zx`, `packages/genz/src/analysis/uniqueness/function/demand/trace_demand.zx`（及同目录按需新增的精简局部辅助文件）
    - 实证根因：`loop` 中 `n=350..525` 条顺序 `s.i += 1` 搭配含集合字段（如 `out: u32[]`）的状态对象，会生成深度 `~3n`（`1,050..1,600` 层）的 `Field -> Reference -> Object` 不可变链；`visit_levels.zx`、`visit_tracked.zx`、`trace_demand.zx` 均为无深度上限的非尾递归函数，单帧含大上下文，约 `1,050` 层即击穿 macOS ARM64 `8 MB` 主线程栈守卫页（`Segmentation fault`）。
    - 改法：将 `visit_levels.zx`、`visit_tracked.zx` 改为基于紧凑 `Frame[]` 显式栈的 `loop` 迭代（不把 `Environment`/`known`/`reads`/`slot_deps` 拷进帧，叶子节点零入栈快路径），将 `trace_demand.zx` 改为显式 `Request[]` DFS 工作栈（单子分支原地覆写当前请求零分配快路径），100% 保持既有语义、访问顺序与 `smoke_stage1.py` 性能。

- [x] **Track B（补齐 `TypeMerge` 与 `DX-21` 回归测试）**
    - **OWNS**: `packages/test/tests/ergonomics/dx123_diagnostics_test.zig`
    - 在 `dx123_diagnostics_test.zig` 新增两条回归测试：
        1. `DX-21`：525 条纯顺序 `s.i += 1` + `s.out = s.out.push(in.x).value`（同时覆盖空数组推导 `out: []` 与显式类型注解 `const empty: u32[] = []` 两种情形，验证 `compileVerified` 与 `zxc check` 均通过且无栈溢出）；
        2. `TypeMerge` 前向引用去重回归：多模块跨文件 RX/ZX 项目，在基础类型表超过 64 个类型且含前向类型引用时，两个分支或跨模块返回同一大型结构类型不触发伪 `type_mismatch: input uses require different concrete types`。

---

## 二、主控串行集成与 `--diagnosis-gate` 验收

- [x] 核实 `n=525` 纯顺序 `s.i += 1` 在 `zxc check`、`zxc build` 与 `compileVerified` 下全绿（若 `zxc emit` 仍存在其余深递归帧则同步排查修复）；
- [x] 执行三阶段逐字节不动点（`export ZXC_RESIDENT_GENERATOR=0`，`w562-stage2 == w562-stage3`），固定 `w562-stage3` 至 `.zig-cache/.cleanup-keep` 与 `.zig-cache/verification-tmp/.cleanup-keep`；
- [x] 在完全空闲环境下连续独立运行 3 次 `smoke_stage1.py`（`--max-bin-mb 0.0 --max-wall-s 12.0 --max-rss-mb 1200.0`，确认稳态 `<= 11.4s` / `<= 1200 MB`）；
- [x] 重建 `packages/cli`（`ReleaseSafe`）并全量通过 CLI 测试、`compiler` 单测、`packages/test` 核心套件、`test-arena`、`verify_tier1.py`、`doc_examples_drift_test.ts`、Python 单测、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`；
- [x] 勾选 `docs/todos_self_hosted.md` `DX-21` `[x]`，更新 `docs/自举执行计划/waves/wave-562.md` 与 `docs/自举执行计划/HANDOFF.md`，提交 `fix(compiler): ...` 并推送。
