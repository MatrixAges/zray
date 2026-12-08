# Wave 204：`genz` 唯一性分析输出槽位敏感 `out_held` 传播、`slot_walk` 原地缓冲区复用与 Tier 2 引导器晋升（`w204-stage2`）

> 基线：`06fa27968` · 前序引导器：`w198-stage2`（`12.00 MB`）· 新晋升固定 `stage0`：**`.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap`**（`12.47 MB`，SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`）· 零新增四类越界、零 `RawCode`、`@ptrCast` 净变 `+0`、`op_switch` 净变 `+0`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 背景与根因

- `SH4-D` + `SH4-F`（`compiler/rx/analysis/inference` + `constraints.zig`）首轮试点（已归档并干净回退至 `.zig-cache/verification-tmp/w204-sh4df-pilot1.{patch,tar.gz}`，留待下波应用）暴露了 `genz` 唯一性分析跨函数摘要的一个通用精度缺口：
    - `flow/body/analyze.rx` 原仅维护整函数输出维度的 1D `held: bool[]`（任意输出字段持有的输入槽位均置 `true`），且 `flow/body/invocation.zx` 对跨函数调用按整个 `held` 与节点维度 `expanded[payload]` 展开，未按实际被观测/返回的 `in.point.slot`（输出槽位 `o`）切片区分；
    - 当 `<Loop><Call module="loop_step" /></Loop>` 模式（如 `solve/step.rx`、`solve/iterate.rx`、`graph/field.rx` 等）在循环状态或请求包装中透传只读大状态并仅向只读分支返回轻量 `outcome` 时，整函数 `held` 会把 `request` 全部输入数组槽位污染为 `held = true`，迫使调用方在调用点批量插入 `zx_weaken_*`（`.cap = 0`），把原地独占更新退化为每轮 $O(N^2)$ 整表克隆（实测将冷 `main.json` RSS 推爆至 12 GB OOM）。
- 按 `AGENTS.md`「遇到通用语言/标准库/生成器能力缺失时，先补齐并独立验收，再迁移消费代码」，本波独立补齐生成器 `out_held` 能力并完成 Tier 2 三阶段不动点验收。

## 2. 本波核心改动

1. **输出槽位敏感 `out_held`（`O × I` 行主序精确摘要 + 空切片回落编码）**：
    - 在 [replay/ordered/model.zx](../../../packages/genz/src/analysis/uniqueness/replay/ordered/model.zx)、[flow/initial/{model,row,summaries}.zx](../../../packages/genz/src/analysis/uniqueness/flow/initial/model.zx)、[flow/body/model.zx](../../../packages/genz/src/analysis/uniqueness/flow/body/model.zx) 引入 `out_held: bool[]`（仅当多输出且存在比并集 `held` 更细的 `false` 槽位且 `out_count * in_count <= 2048` 时保存精确矩阵；否则为空 `[]` 回落 `held` 以零内存膨胀保持兼容）。
    - 在 [flow/body/slot_held.zx](../../../packages/genz/src/analysis/uniqueness/flow/body/slot_held.zx)、[slot_check.zx](../../../packages/genz/src/analysis/uniqueness/flow/body/slot_check.zx)、[slot_quick.zx](../../../packages/genz/src/analysis/uniqueness/flow/body/slot_quick.zx)、[flow/body/text.rx](../../../packages/genz/src/analysis/uniqueness/flow/body/text.rx) 与 [flow/body/analyze.rx](../../../packages/genz/src/analysis/uniqueness/flow/body/analyze.rx) 实现按输出槽位 `0..out_count-1` 跟踪与并集归并，在 [flow/body/invocation.zx](../../../packages/genz/src/analysis/uniqueness/flow/body/invocation.zx) 按 `out_slot * in_count` 切片读取 `out_held`（`has_slice` 时直接依赖 `queue.visited` 对 `(node, slot)` 去重而非节点级 `expanded[payload]`）。
2. **`slot_walk.zx` 原地缓冲区复用（消零 `+28 MB` RSS / `+0.9s` 耗时开销）**：
    - 初版 `slot_held` 在循环内每输出槽位调用独立 `walk`（反复分配 `visited`/`expanded`/`pending`/`reached`/`roots`），导致 `w204-stage2` 冒烟升高至 `270 MB / 7.33s`；
    - 新增 [flow/body/slot_walk.zx](../../../packages/genz/src/analysis/uniqueness/flow/body/slot_walk.zx)，与 `slot_held` 预先分配 `visited`/`expanded`/`pending`/`reached`/`roots` 并在每输出槽迭代间原地清零复用，`zxc lint --warn-loop-copy` 零告警，使 `w204-stage2` 冒烟回落至 **`242 MB / 6.41s`**（耗时反超 `w198-stage2` 阶段基线 `6.45s`、二进制体积降为 **`12.47 MB`**）。
3. **求解器调度与持久化磁盘缓存同步（`v18 -> v19`）**：
    - 更新 [flow/solve/{visit_input,apply_layer,batch_publish,fixpoint_apply,fixpoint_detach,fixpoint_pop,memo_lookup}.zx](../../../packages/genz/src/analysis/uniqueness/flow/solve/visit_input.zx)、[flow/memo/compatible.zx](../../../packages/genz/src/analysis/uniqueness/flow/memo/compatible.zx)、[retain/flow.zx](../../../packages/genz/src/analysis/uniqueness/retain/flow.zx) 与 `memo/disk/*`（升级魔数至 `zxc.uniqueness.memo.v19`），并在 [zx/uniqueness/trace.zig](../../../packages/genz/src/zx/uniqueness/trace.zig) 追加 `.out_held` 字段描述符（`+1L`）。

## 3. 工作量证明与诊断门禁（`audit_wave.py --diagnosis-gate`）

- `AUDIT=PASS POW=EXEMPT(diagnosis) GATE=diagnosis BASE=HEAD FILES_ZIG=1`
- **Zig 变更**：`PROD_ZIG: +1 -0`（`packages/genz/src/zx/uniqueness/trace.zig`）、`SEED_NET: +0`、`MAX_SINGLE: +1`（`<= 50`）
- **有效 RX/ZX**：`EFF_RX_ZX: +422 (eff +469/-47, raw +632/-53 net +579, new_files=4, unref=0, micro_wrap=0)`
- **合规**：`ptrCast=+0(+0/-0)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0(+0/-0)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 4. 实测验证（Tier 2，均在终版源码后执行通过）

1. **三阶段不动点自编译与 `zx_weaken_*` 收敛**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：
    - `w204-stage1`（由 `w198-stage2` 编译）冷冒烟 `smoke_stage1.py`：`wall=7.15s max_rss=242MB bin=12.49MB STAGE1_SMOKE=PASS`（`infer 2173ms, emit 3051ms, write 284ms`）；
    - `w204-stage2`（由 `w204-stage1` 编译）冷冒烟 `smoke_stage1.py`：**`wall=6.41s max_rss=242MB bin=12.47MB STAGE1_SMOKE=PASS`**（`infer 2159ms, emit 3067ms, write 261ms`，较初版 `slot_held` `270 MB / 7.33s` 降低 `-28 MB / -0.92s`）；
    - 统计 `w204-stage2` 阶段 `execution/part_*` 生成 Zig 中 `zx_weaken_*` 引用数由 `1994`（`541` 文件）降至 **`1926`**（`525` 文件）；
    - `w204-stage3`（由 `w204-stage2` 编译）完成编译，`cmp w204-stage2 w204-stage3` 报告 **`STAGE2_EQ_STAGE3=PASS`**（逐字节完全一致，`w204-stage2` 晋升为新固定 `stage0`，SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`；清理 `w204-stage1`/`w204-stage3` 临时目录）。
2. **源码格式、lint 与 Zig 检查**：
    - `./packages/cli/zig-out/bin/zxc fmt --write packages/genz/src/analysis/uniqueness` 与 `zxc lint --warn-loop-copy packages/genz/src/analysis/uniqueness/flow/body`（含 `slot_walk.zx`、`slot_held.zx`、`slot_quick.zx`、`slot_check.zx`、`invocation.zx`）零报错零告警；
    - `zig ast-check packages/genz/src/zx/uniqueness/trace.zig`、`git diff --check` 通过。
3. **编译器与端到端测试**（均以 `w204-stage2` 驱动）：
    - `packages/compiler`：`zig build test test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w204-stage2/bin/zxc-bootstrap`（exit 0）；
    - `packages/test`：`zig build test-midend-opt test-loop-string-copy test-ownership-contracts test-rx-inference test-persistent-cache test-map-set -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w204-stage2/bin/zxc-bootstrap`（exit 0，`test-persistent-cache` 5/5 pass）。
4. **规则与门禁审计**：
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --verbose`（`AUDIT=PASS`）；
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）。
