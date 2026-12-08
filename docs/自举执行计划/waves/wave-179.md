# Wave 179 收口记录（Tier 1 · 纯 `100x` 冷态耗时/RSS 波 · `Phase B2` Part 6 消除所有权全类型表 `references` 扫描与传递）

> 基线：`b225504b0`（Wave 178 / `Phase B2` Part 5）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（Pilot 1 试错回退 + Pilot 2a/2b 落地收口）

1. **Pilot 1（试错与及时回退，`backends/zig/output.zig` & `shared_generation.zig`）**：
    - 验证 `writeReleasing` 在释放 `tree_scratch` 与 `bundle.arena` 前先克隆全部 `Mirror.Sections` 文本的方案；实测因释放前在内存中同时保留第 3 份镜像文本拷贝导致 `07_write_done` `max_rss` 逆增 `+47 MB`（`298 -> 345 MB`、`smoke_stage1 291 -> 320 MB`），严格按实测信号当即干净回退，留待后续做流式直接落盘与单份文本消费改造。
2. **Pilot 2a & 2b（`packages/compiler/src/zx/ownership/**` 与 `semantic.zx` 全类型表扫描消解）**：
    - 彻底消除每个模块在所有权检查前对整张 `types` 表全量预建 `references: bool[]` 的扫描：将全目录 14 处按 `type_id` 下标访问 `references[...]` 替换为按需 `referenceType({ types, id })`（保留 4 处按局部/树位置索引的 `layout.references[...]` / `tree.references[...]` 精确判断）。
    - 更新 [semantic.zx](packages/compiler/src/zx/modules/facade/semantic.zx) 从 `ownership/ir/input_model` 导入 `NativeInput` / `OwnershipInput`，全链路删除死参数/死字段 `references: bool[]`（覆盖 `check.rx`、`initialize.rx`、`ir/prepare.rx`、`layout/*`、`facts/*`、`loops/activations/*`、`runtime/**` 等 47 个文件）并物理删除 [packages/compiler/src/zx/ownership/ir/references.zx](packages/compiler/src/zx/ownership/ir/references.zx)。

## 2. 实测对比、测试与门禁结果

| 指标（冷 `main.json` · 空 `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |   Wave 178 基线 (`b225504b0`) | Wave 179 干净 `stage2`（新代码自生成效应） |                      变化 (`stage2` vs 基线) |
| --------------------------------------------------------------------------------- | ----------------------------: | -----------------------------------------: | -------------------------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                        |   `7.94s / 291 MB / 11.36 MB` |            **`7.84s / 291 MB / 11.35 MB`** |            **`-0.10s` wall, `-0.01 MB` bin** |
| `ZXC_PROFILE=1` 冷墙钟 / CPU (`user`)                                             |              `6.92s / 29.11s` |                       **`6.58s / 28.35s`** | **-0.34s wall, -0.76s CPU (`-15.05B` 指令)** |
| 退休指令数 (`instructions retired`)                                               |             `431,884,154,100` |                      **`416,838,167,111`** |                      **`-15.05B` (`-3.5%`)** |
| 全程 `/usr/bin/time -l` `max_rss`                                                 | `298.75 MB` (`313,262,080 B`) |          **`289.14 MB` (`303,185,920 B`)** |                     **`-9.61 MB` (`-3.2%`)** |
| `peak memory footprint`                                                           | `290.80 MB` (`304,941,192 B`) |          **`284.59 MB` (`298,419,448 B`)** |                               **`-6.21 MB`** |
| `03e_compile_done` `dt` / `max_rss`                                               |           `+1533ms / +283 MB` |                    **`+1508ms / +289 MB`** |                                      `-25ms` |
| `07_write_done` `dt` / `max_rss`                                                  |            `+582ms / +298 MB` |                     **`+311ms / +289 MB`** |     **`07_write` 不再抬升全局峰值（-9 MB）** |

- **5 清单冷编译（干净 `stage2`，空 `out+cache`）**：`collections`、`growth`、`host`、`execution`（`infer 4736ms, emit 3561ms, write 283ms`）、`main`（`infer 2903ms, emit 3010ms, write 311ms`）— **5/5 PASS**。
- **Tier 1 定向回归矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...`）**：
    - `packages/compiler` `zig build test` — PASS。
    - `packages/cli` `zig build test` — PASS。
    - `packages/test` 目标套：`test-midend-opt`、`test-rx-store-runtime`、`test-rx-state-app`、`test-type-validation`、`test-recursive-types`、`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts` — 全部 PASS。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +0 -0`、`EFF_RX_ZX -92`、`raw +148/-250`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`unref=0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波聚焦方向（继续 `100x` 冷墙钟与亚 200 MB RSS 攻关）

1. **消除重复构图与紧缩 `02a_prefetch_done`（`SyntaxChunk` `97 MB`，总增量 `+110 MB`）**：
    - 核查 `shared_generation.zig` 与 `project.zig` 连续调用 `source_graph.build` 触发两次 `02a_prefetch_done` 的重复开销及 `SyntaxChunk` 常驻负载。
2. **削减 `05c1_settle_done`（首轮 `1,142 ms`，全 `05c` `~1.85s`）与 `06b_funcs_done`（`657 ms`）、`03d_solver_done`（`737 ms`）**：
    - 围绕 `packages/genz/src/analysis/uniqueness/` 与 `rx/analysis/` / `zx/analysis/` 热路径剖析指令与内存分配热点；随后同步梳理 `07_write_done` 无拷贝流式落盘降 RSS 路线，为 `Phase C1+C2` 铺平路径。
