# Wave 200：`SH2-E` `map_runtime.zig`（2,044L）纯 RX/ZX 迁移与整文件清退

> 基线：`d56c43ce6`（Wave 199）· 固定 `stage0`：**`.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap`**（`12.00 MB`、SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`）· 零新增四类越界、零 `RawCode`、零 `@ptrCast`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波核心改动

1. **表达式级降低迁移与 Pilot 验证（`packages/genz/src/analysis/map_runtime/`, 7 份纯 ZX）**：
    - 新增 [program_has_maps.zx](../../../packages/genz/src/analysis/map_runtime/program_has_maps.zx)、[is_exclusive.zx](../../../packages/genz/src/analysis/map_runtime/is_exclusive.zx)、[arg_to_abi.zx](../../../packages/genz/src/analysis/map_runtime/arg_to_abi.zx)、[opt_to_state.zx](../../../packages/genz/src/analysis/map_runtime/opt_to_state.zx)、[wrap_pair.zx](../../../packages/genz/src/analysis/map_runtime/wrap_pair.zx)、[emit_literal.zx](../../../packages/genz/src/analysis/map_runtime/emit_literal.zx)、[emit_operation.zx](../../../packages/genz/src/analysis/map_runtime/emit_operation.zx)（覆盖 `Length`/`MapGet`/`MapHas`/`MapSet`/`MapDelete`/`SetAdd`/`SetHas`/`SetDelete` 8 类操作及唯一性原地判据）；
    - 在 [exports.zx](../../../packages/genz/src/analysis/facade/exports.zx) 导出 `map_runtime_emit_literal` 与 `map_runtime_emit_operation`，替换 [evaluate.zig](../../../packages/genz/src/zx/expressions/evaluate.zig) 全 5 处 `map_runtime.zig` 调用（`+33` 净行，`op_switch=+0`）；
    - Pilot 构建 `w200-pilot-stage1` 并实测 `smoke_stage1.py`（`wall=6.08s max_rss=247MB bin=12.18MB STAGE1_SMOKE=PASS`）及 `packages/test` `test-map-set`（exit 0、`PHASE1_TEST_MAP_SET=PASS`）后扩面。
2. **`ZxMap` / `ZxSet` 运行时声明 AST 迁移（`packages/genz/src/analysis/map_runtime/declarations/` + `types/definitions/`）**：
    - 建立共享底座（[model.zx](../../../packages/genz/src/analysis/map_runtime/declarations/model.zx)、[prepare.zx](../../../packages/genz/src/analysis/map_runtime/declarations/prepare.zx)、16 份 `ast/*.zx` 基础列构造器）与分组纯 RX/ZX 构建流水线：`hash/`（13 `.zx` + [build_hash.rx](../../../packages/genz/src/analysis/map_runtime/declarations/hash/build_hash.rx)）、`eql/`（6 `.zx` + [build_eql.rx](../../../packages/genz/src/analysis/map_runtime/declarations/eql/build_eql.rx)）、`table/`（18 `.zx`）、`mutate/`（26 `.zx`）、`containers/`（4 `.zx`）、[publish.zx](../../../packages/genz/src/analysis/map_runtime/declarations/publish.zx) 及 [build.rx](../../../packages/genz/src/analysis/map_runtime/declarations/build.rx)（合计 86 `.zx` + 3 `.rx`）；
    - 在 `packages/genz/src/analysis/types/definitions/` 新增 [map_origin.zx](../../../packages/genz/src/analysis/types/definitions/map_origin.zx)（累计 `abi` + `state` + 可选 `growth` 的 `expression_base`/`statement_base`/`field_base`/`declaration_base`）与 [map.rx](../../../packages/genz/src/analysis/types/definitions/map.rx)，更新 [bundle_model.zx](../../../packages/genz/src/analysis/types/definitions/bundle_model.zx) 与 [build.rx](../../../packages/genz/src/analysis/types/definitions/build.rx)；
    - 精简 [types.zig](../../../packages/genz/src/zx/types.zig)（`-9L`，删除手写 `MapRuntime` 调用并改为消费 `result.maps`），物理 `git rm` [map_runtime.zig](../../../packages/genz/src/zx/map_runtime.zig)（`-2,044L`），并在 [todos_self_hosted.md](../../todos_self_hosted.md) 勾选 `[x] map_runtime.zig`。

## 2. 工作量证明（`audit_wave.py --wave-gate`）

- `AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=3`
- **总 Zig 净删行**：`PROD_ZIG: +65 -2085 NET=-2020`（`RATIO=0.0312`、`DEL_FILES=1`，满足千行大文件单删 `PROD_ZIG_NET <= -1,800` 豁免标准）
- **单文件最大 Zig 净增**：`+33 (packages/genz/src/zx/expressions/evaluate.zig)`（严格 `<= 50`）
- **seed Zig 净变**：`SEED_NET: +0`
- **有效 RX/ZX**：`EFF_RX_ZX: +7097 (eff +7097/-0, raw +11461/-0 net +11461, new_files=98, unref=0, micro_wrap=0)`
- **合规**：`ptrCast=+0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 3. 实测验证（Tier 1，均在终版代码编辑后重跑通过）

1. **`w200-stage1` 构建与冷冒烟**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2`）：
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w200-stage1/bin/zxc-bootstrap`：**`wall=6.25s max_rss=250MB bin=12.43MB STAGE1_SMOKE=PASS`**（`w198-stage2` 对比远优于 `<= 12s / <= 1200MB / <= 13MB` 红线；验毕已清理 `w200-stage1`）。
2. **源码格式与 lint（`packages/cli/zig-out/bin/zxc`）**：
    - 全部新增/修改 `.zx`/`.rx` 文件通过 `zxc fmt --write` 与 `zxc lint`；全部修改 `.zig` 文件通过 `zig fmt` 与 `zig ast-check`。
3. **Tier 1 多包回归（复用 `w198-stage2`，`ReleaseSmall`）**：
    - `packages/test`（`-Dgenerated-partitions=4`）：`zig build test-map-set test-loop-string-copy`（exit 0）
    - `packages/compiler`：`zig build test -Dgenerated-partitions=4`（exit 0）与 `zig build test-rx -Dgenerated-partitions=0`（exit 0）
    - `packages/cli`（`-Dgenerated-partitions=4`）：`zig build` & `zig build test`（exit 0，`FINAL_W200_VERIFICATION=PASS`）。
4. **规则检查**：
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS POW=PASS`）
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）
