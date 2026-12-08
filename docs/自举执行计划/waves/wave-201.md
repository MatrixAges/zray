# Wave 201：`SH-4.2` / `SH-4.3` `rx/analysis` 单趟 `GraphState` 统一与 `RxExecuteInference` 闭环收口

> 基线：`d1ffdb803` · 固定 `stage0`：**`.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap`**（`12.00 MB`，SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`）· 零新增四类越界、零 `RawCode`、`@ptrCast` 净减 9 处、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波核心改动

1. **统一 `GraphState` + `RxExecuteInference` 推演闭环与中间宿主退役**：
    - 将推理阶段执行循环、集合/签名阶段调度及 `object_closure` / `bindings` / `sequences` 等逻辑收口进 `execution_facade`（`RxExecuteInference`）与纯 RX/ZX 流水线，物理删除 [bindings.zig](../../../packages/compiler/src/rx/analysis/inference/bindings.zig)（`-75L`）、[replay.zig](../../../packages/compiler/src/rx/analysis/inference/object_closure/replay.zig)（`-347L`）与冗余 [immediate.rx](../../../packages/compiler/src/rx/analysis/inference/index/immediate.rx)；
    - 在 [views.zx](../../../packages/compiler/src/rx/analysis/inference/solve/views.zx) 补齐 `NodeColumns`（`ranks` / `readiness_producers`），并在 [types.zig](../../../packages/compiler/src/rx/analysis/inference/types.zig) 新增零拷贝投影 `Graph.graphState(State, base_index)`，统一替换 `RxExecuteInference`、`RxResolveSignature`、`Collection`、`known`、`assignment/registration`、`unify`、`fields`、`optional`、`scalar` 与 `scope` 各自手写的局部视图结构与指针绑定样板；
    - 物理退役死去/多余的三项 facade 操作及辅助文件：`RxResolveIndex`、`RxKnownLookup` 与 `RxObjectView`（同步清理 `facade/`、`execution_facade/` 与 `nodes.zig` 依赖）。
2. **宿主 Zig 瘦身（0 文件正增长）**：
    - [object_closure/replay.zig](../../../packages/compiler/src/rx/analysis/inference/object_closure/replay.zig) `-347L`、[sequences.zig](../../../packages/compiler/src/rx/analysis/inference/sequences.zig) `-230L`、[types.zig](../../../packages/compiler/src/rx/analysis/inference/types.zig) `-209L`、[bindings.zig](../../../packages/compiler/src/rx/analysis/inference/bindings.zig) `-75L`、[constraints.zig](../../../packages/compiler/src/rx/analysis/project/constraints.zig) `-66L`、[signatures.zig](../../../packages/compiler/src/rx/analysis/project/signatures.zig) `-39L`、[project.zig](../../../packages/compiler/src/rx/analysis/project.zig) `-33L`、[scope.zig](../../../packages/compiler/src/rx/analysis/inference/scope.zig) `-11L`、[nodes.zig](../../../packages/compiler/src/rx/analysis/inference/nodes.zig) `-1L`；
    - [todos_self_hosted.md](../../todos_self_hosted.md) `SH4-E` 对应过渡驱动自举清退条目勾选 `[x]`。

## 2. 工作量证明（`audit_wave.py --wave-gate`）

- `AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=9`
- **总 Zig 净删行**：`PROD_ZIG: +450 -1461 NET=-1011`（`RATIO=0.3080`、`DEL_FILES=2`）
- **单文件最大 Zig 净增**：`-1 (packages/compiler/src/rx/analysis/inference/nodes.zig)`（全部修改 `.zig` 均为净减，`<= 50`）
- **seed Zig 净变**：`SEED_NET: +0`
- **有效 RX/ZX**：`EFF_RX_ZX: +1629 (eff +2263/-634, raw +3343/-1090 net +2253, new_files=44, unref=0, micro_wrap=0)`
- **合规**：`ptrCast=-9(+22/-31)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=-2(+0/-2)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 3. 实测验证（Tier 1，均在终版源码后执行通过）

1. **`w201-pilot-stage1` 构建与冷冒烟**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2`）：
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w201-pilot-stage1/bin/zxc-bootstrap`：**`wall=5.82s max_rss=247MB bin=12.47MB STAGE1_SMOKE=PASS`**（`infer 2138ms, emit 2861ms, write 274ms`，远优于 `<= 12s / <= 1200MB / <= 13MB` 红线；验毕清理 `w201-pilot-stage1`）。
2. **源码格式、lint 与 Zig 检查**：
    - `./packages/cli/zig-out/bin/zxc fmt --write` 与 `zxc lint`（`inference`/`project`/`execution_facade`，以及 `facade --max-lines 600`）全部通过；
    - `zig ast-check` 覆盖全部修改 `.zig` 文件，`git diff --check` 通过。
3. **编译器测试**：
    - `packages/compiler`：`zig build test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2`（exit 0）。
4. **规则检查**：
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS POW=PASS`）
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）
