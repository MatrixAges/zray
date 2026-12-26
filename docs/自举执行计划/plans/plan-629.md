# Plan 629 — `MVS-6a` 编译器与运行时底座（SwissTable 标签碰撞循环 & 标量 `MutProject` Drop 安全）

> 严格遵守 `AR-31`（编译器/运行时完善与业务基准迁移分提交）与 `PROD_ZIG: +0 -0`；所有子代理均 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`、`--owns` 严格互斥、严禁子代理跑 `zig build`。

## 并发执行轨道（严格互斥 `--owns`）

- [x] **轨道 A (`--owns packages/genz/src/analysis/uniqueness/owned`) — 标量 `MutProject` 借用与 `zx.drop` 兼容**：
    - [x] 新增 `drop_mut_safe.zx`（`<= 220` 行）：从 `u` 向上穿透 `Index`/`Field`/`TupleField`（深度 `<= 4`）识别唯一 `Scope` 绑定的纯值 `MutProject`（`table.rhs[proj] == 0`），检验该绑定在所有活跃使用点均为纯标量读链或纯标量 `MutWrite`（写入地点本身 `storageFree`，非 `rhs`/逃逸/`Call`/`MutRef`/嵌套 `MutProject`）。
    - [x] 更新 `drop_scope_safe.zx`：引入 `isScalarMutProject`，在 `heap_uses` 过滤中同步豁免安全标量 `MutProject` 借用，确保持 `mut p = s.nodes[prev]; p.next = ...` 与 `ListUpdate` 驱逐覆写共存时不断失 `zx.drop(`。
    - [x] Rev 2（循环写收集健全性修复）：更新 `drop_value.zx` 与 `drop_iter.zx`，在 `collectIterWrites` 中扫描指向 `(loop_sym, field_id)` 的 `MutProject` / `MutRef` / `MutWrite`，仅放行安全标量 `MutProject`（`isScalarMutProject`）与标量 `MutRef`/`MutWrite`（`storageFree`），其余保守置 `ok = false` 阻断不安全 `zx.drop`。
    - [x] 运行作用域 `zxc format --write`、`zxc lint` 与 `git diff --check`。

- [x] **轨道 B (`--owns packages/genz/src/analysis/map_runtime/declarations/mutate`) — SwissTable 快路径 16 槽位全匹配循环与无条件空槽直插**：
    - [x] 更新 `set_fast.zx` + `set_fast_exprs.zx`（`setWithCap`）：用 `while (ms != 0) { ... ms = ms & (ms - 1); }` 扫完 16 槽组全部 `tag` 命中，未命中后无条件继续检测空槽 `em` 并内联插入，消除 ~9% 假标签碰撞落回冷态 `setSlow`。
    - [x] 更新 `get_or_put_fast.zx`（及按需 `get_or_put_exprs.zx`，`getOrPutDefaultEntry`）：补齐同等全匹配循环与无条件空槽内联插入，消除假碰撞落回 `getOrPutDefaultSlow`。
    - [x] 确保修改文件均 `<= 360` 行并运行作用域 `zxc format --write`、`zxc lint` 与 `git diff --check`。

- [x] **轨道 C (`--owns packages/test/tests/ownership/bt17_memory_model_test.zig`) — `MVS-6a` 回归与反例单测**：
    - [x] 新增 3 项端到端单测：（1）标量 `MutProject` 修改 `.next` 与 `ListUpdate` 驱逐共存时保留 `zx.drop(`、零泄漏且峰值 `< 128 KiB`；（2）反例：经两个 `MutProject` 借用向两槽位写入共享 `u64[]` 时禁发 `zx.drop(`、零双释放；（3）高频 7-bit `h2` 标签碰撞 + 扩容下 `Map.set` 与 `mut bucket = s.m.get(k) ?? []` 快路径校验和与 OOM 正确性。
    - [x] 运行 `zig ast-check` 与 `git diff --check`。

## 串行收口验收（主控执行）

- [x] 3 轨完成后立即 `kill` 清理全部子代理；串行编译 `w629-stage1` 并重编 `./zig-out/bin/zxc`。
- [x] 跑通 `test-bt17`（常规 + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`）、`test-mut`、`test-ownership-contracts`、`test-cz1`、`test-zc-zero-copy`、`test-function-updates`、`test-m2a`、`test-rt-debug`、`test-state`、`test-module-generation`、`test-library-link`。
- [x] 核查生成 `map_insert_u64.zig` 快路径循环，并跑空闲隔离 `run_bench.py --only map_insert_u64,nested_map_vec_mut,alloc_churn_mixed,str_push,forest_lru_64x64,interner_100k`。
- [x] `w629-stage2 == w629-stage3` 三阶段逐字节不动点、`3×` 空载 `smoke_stage1.py`、`compiler -p4/-p0`、`pkgs`、`cli`、根 `zig build`。
- [x] `format:check`、`test:rules`、作用域 `zxc lint`、`check_repo_rules.py`、更新 `.cleanup-keep` 并清缓存、更新 `wave-629.md` / `HANDOFF.md`、通过 `audit_wave.py --diagnosis-gate` 后全量提交推送。
