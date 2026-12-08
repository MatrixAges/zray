# Wave 199：`docs/todos_self_hosted.md` 首波（`SH2-E` `loop_copy.zig` + `string_append.zig` 纯 ZX 迁移与整文件清退）

> 基线：`f4894ea98`（Wave 198）· 固定 `stage0`：**`.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap`**（`12.00 MB`、SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`）· **全仓正式进入 `docs/todos_self_hosted.md` 自举收口与 `--wave-gate` 强门禁** · 零新增四类越界、零 `RawCode`、零 `@ptrCast`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波核心改动

1. **修订 `docs/todos_self_hosted.md`（`SH-0` & `SH2-E` 对账）**：
    - 标注 `SH-0` 中 `Lower` / `AstSink` 剥离前置依赖 `SH-2`，并将后补入 `packages/genz/src/zx/` 的 `loop_copy.zig`（604L）、`string_append.zig`（1,099L）与 `map_runtime.zig`（2,044L）纳入 `SH2-E` 迁移清单；验收完成后即时勾选 `[x] loop_copy.zig` 与 `[x] string_append.zig`。
2. **`loop_copy.zig`（604L）纯 ZX 迁移与删除（`packages/genz`）**：
    - 新增 `packages/genz/src/analysis/loop_copy/` 10 份纯 ZX 模块（[model.zx](../../../packages/genz/src/analysis/loop_copy/model.zx)、[resolve_name.zx](../../../packages/genz/src/analysis/loop_copy/resolve_name.zx)、[alias_witness.zx](../../../packages/genz/src/analysis/loop_copy/alias_witness.zx)、[classify_expr.zx](../../../packages/genz/src/analysis/loop_copy/classify_expr.zx)、[is_transferred.zx](../../../packages/genz/src/analysis/loop_copy/is_transferred.zx)、[inspect_expr.zx](../../../packages/genz/src/analysis/loop_copy/inspect_expr.zx)、[seed_frames.zx](../../../packages/genz/src/analysis/loop_copy/seed_frames.zx)、[collect_body.zx](../../../packages/genz/src/analysis/loop_copy/collect_body.zx)、[analyze.zx](../../../packages/genz/src/analysis/loop_copy/analyze.zx)、[format.zx](../../../packages/genz/src/analysis/loop_copy/format.zx)）；
    - 在 [exports.zx](../../../packages/genz/src/analysis/facade/exports.zx) 导出 `loop_copy_analyze` 与 `loop_copy_format`，由 [render.zig](../../../packages/genz/src/zx/render.zig) 薄边界调用（`+46` 净行），物理 `git rm` [loop_copy.zig](../../../packages/genz/src/zx/loop_copy.zig)（`-604L`）。
    - 先行试点构建 `w199-pilot-stage1` 并验证 `smoke_stage1.py`（`wall=7.98s max_rss=235MB bin=12.02MB STAGE1_SMOKE=PASS`）及 `packages/test` `test-loop-string-copy` + `test-map-set`（`27/27 steps; 14/14 tests passed`）。
3. **`string_append.zig`（1,099L）纯 ZX 迁移与删除（`packages/genz`）**：
    - 新增 `packages/genz/src/analysis/string_append/` 12 份纯 ZX 模块：分析端（[model.zx](../../../packages/genz/src/analysis/string_append/model.zx)、[match_template.zx](../../../packages/genz/src/analysis/string_append/match_template.zx)、[validate_accesses.zx](../../../packages/genz/src/analysis/string_append/validate_accesses.zx)、[scan_fields.zx](../../../packages/genz/src/analysis/string_append/scan_fields.zx)、[analyze_loop.zx](../../../packages/genz/src/analysis/string_append/analyze_loop.zx)、[collect_sites.zx](../../../packages/genz/src/analysis/string_append/collect_sites.zx)、[program_needs_growth.zx](../../../packages/genz/src/analysis/string_append/program_needs_growth.zx)）与结构化 AST 发射端（[named_ref.zx](../../../packages/genz/src/analysis/string_append/named_ref.zx)、[wrap_buffers.zx](../../../packages/genz/src/analysis/string_append/wrap_buffers.zx)、[emit_piece.zx](../../../packages/genz/src/analysis/string_append/emit_piece.zx)、[emit_init.zx](../../../packages/genz/src/analysis/string_append/emit_init.zx)、[emit_copy.zx](../../../packages/genz/src/analysis/string_append/emit_copy.zx)、[emit_append.zx](../../../packages/genz/src/analysis/string_append/emit_append.zx)）；
    - 为 [types/definitions/bundle_model.zx](../../../packages/genz/src/analysis/types/definitions/bundle_model.zx)、[build.rx](../../../packages/genz/src/analysis/types/definitions/build.rx) 与 [growth.rx](../../../packages/genz/src/analysis/types/definitions/growth.rx) 增加 `force_growth: bool`，直接复用 `analysis/growth/` 声明淘汰手写 `emitGrowthDecls`；
    - 在 [exports.zx](../../../packages/genz/src/analysis/facade/exports.zx) 导出 `string_append_program_needs_growth`、`string_append_analyze_loop`、`string_append_wrap_buffers` 与 `string_append_emit_append`，并在 [types.zig](../../../packages/genz/src/zx/types.zig)（`+21`）、[lower.zig](../../../packages/genz/src/zx/lower.zig)（`+19`）、[iteration.zig](../../../packages/genz/src/zx/iteration.zig)（`+41`）、[evaluate.zig](../../../packages/genz/src/zx/expressions/evaluate.zig)（`+35`）及 [publication.zig](../../../packages/genz/src/zx/construction/publication.zig)（`+13`，共享 `appendAstFragment`）保留极薄接入；物理 `git rm` [string_append.zig](../../../packages/genz/src/zx/string_append.zig)（`-1,099L`）。

## 2. 工作量证明（`audit_wave.py --wave-gate`）

- `AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=8`
- **总 Zig 净删行**：`PROD_ZIG: +205 -1733 NET=-1528`（`RATIO=0.1183`，`DEL_FILES=2`：`loop_copy.zig` `-604L`、`string_append.zig` `-1,099L`）
- **单文件最大 Zig 净增**：`+46 (packages/genz/src/zx/render.zig)`（严格 `<= 50`，其余保留文件均为 `+41`/`+35`/`+21`/`+19`/`+13`）
- **seed Zig 净变**：`SEED_NET: +0`
- **有效 RX/ZX**：`EFF_RX_ZX: +1794 (eff +1797/-3, raw +2742/-3 net +2739, new_files=23, unref=0, micro_wrap=0)`
- **合规**：`unref=0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 3. 实测验证（Tier 1）

1. **`w199-stage1` 构建与冷冒烟**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2`）：
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w199-stage1/bin/zxc-bootstrap`：**`wall=6.07s max_rss=235MB bin=12.16MB STAGE1_SMOKE=PASS`**（较 `w198-stage2` 236–242 MB 未见 RSS 回退，远优于 `<= 12s / <= 1200MB / <= 13MB` 红线；验毕已清理 `w199-stage1`）。
2. **源码格式与 lint（`packages/cli/zig-out/bin/zxc`）**：
    - 全部新增/修改 `.zx`/`.rx` 文件通过 `zxc fmt --write`、`zxc fmt --check` 与 `zxc lint`（**`ZERO_WARN=PASS`**）；全部 6 份修改 `.zig` 文件通过 `zig fmt` 与 `zig ast-check`。
3. **Tier 1 多包回归（复用 `w198-stage2`，`ReleaseSmall`）**：
    - `packages/test`（`-Dgenerated-partitions=4`）：`zig build test-loop-string-copy test-map-set`（exit 0）
    - `packages/compiler`：`zig build test -Dgenerated-partitions=4`（exit 0）与 `zig build test-rx -Dgenerated-partitions=0`（exit 0）
    - `packages/cli`（`-Dgenerated-partitions=4`）：`zig build` & `zig build test`（exit 0，`TIER1_ALL=PASS`）。
4. **规则检查**：
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS POW=PASS`）
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）
