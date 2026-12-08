# Wave 185 收口记录（Tier 1 · 纯 `100x` 冷态耗时与缺页优化波 · `Phase B2` Part 12 并行冷读取、`05c` 扁平预构建与 `03b` 签名复用）

> 基线：`bc3154d25`（Wave 184 / `Phase B2` Part 11）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波 4 阶段探针剖析与已交付改动

1. **Step 0 四段精细探针剖析（已全部清除 `[PROBE]` 后还原并验证干净）**：
    - `01_inputs_done`（`348 ms`）：`s1=64ms reads=181ms s2=5ms ext=0ms s3=2ms prep=76ms`——`readRequestFiles` 单线程逐个打开/读取/Blake3 哈希数千个文件耗掉 `181 ms`。
    - `03b_sigs_done`（`463 ms`）：`modules=8901 sigs=4669 load_calls=29959 load_exec=3ms push=0ms deliv=48ms finish=406ms(resolve=400ms publish=3ms)`——`resolveParsed` 每模块各自建/毁 `zx.Arena` 并逐个经 `generated.executeCanonical` 公布即便为空的导出表面。
    - `05c_uniqueness_done`：
        - `Settle #1`：`921 ms`（`pool=864ms reuse=48ms batches=189 raw=12361`）——`189` 层屏障内部交错构建 `Unit.facts`；
        - `Settle #2`：`243 ms`（`pool=191ms reuse=43ms`）、`Settle #3/#4/#5` 各 `60 ms`（`pool=8ms reuse=43ms`、`11,577` 个活跃体仍逐个穿透 `Reuse.apply` RX facade）。
    - `06b_funcs_done`（`706 ms`）：`count=3715 pend=3715 batches=30 fetch=25ms gen=637ms commit=7ms`（Slab 打包已将 `commit` 压至 `7 ms`）。
2. **Pilot 1（[generate_parser.zig](packages/compiler/build/generate_parser.zig) + [files.zig](packages/compiler/build/resident/files.zig) 并行冷态源读取与 Blake3 摘要）**：
    - 在 [files.zig](packages/compiler/build/resident/files.zig) 新增 `extra_arenas`、公开 `hash()` 并添加 `recordPreloaded()`；在 [generate_parser.zig](packages/compiler/build/generate_parser.zig) `readRequestFiles` 中针对冷态一次性构建且 `input.files.len >= 64` 启用最多 12 线程并发打开/读取/计算 Blake3 并由线程私有 `page_allocator` Arena 零拷贝接管：将 `01_inputs_done` 从 `348 ms` 降至 **`232 ms`（`-116 ms`）**，同时让 `host` / `collections` / `growth` 全数提速。
3. **Pilot 2（[driver.zig](packages/genz/src/zx/uniqueness/program/driver.zig) + [visits.zig](packages/genz/src/zx/uniqueness/program/visits.zig) `05c` 扁平并行预构建与无变更 `Reuse` 短路）**：
    - 在 [driver.zig](packages/genz/src/zx/uniqueness/program/driver.zig) `.OpenRounds` 中先用 `pool.runBatch` 单次扁平 12 核饱和预构建全部活跃 `Unit.facts`（写入各 worker `lasting` 域），削减分层屏障期停等（`05c1 #1` `946 -> 865–882 ms`）。
    - 在 [visits.zig](packages/genz/src/zx/uniqueness/program/visits.zig) `Reuse.apply`（`kind == .settled and memo == null`）增加只读预扫描快路径，与 `contributions.zx`/`merge.zx` 语义严格等价短路零变更体，免去无谓 RX facade 往返（`Settle #3/#4/#5` `61 -> 56–57 ms`）。
4. **Pilot 3（[types.zig](packages/compiler/src/zx/analysis/types.zig) + [project.zig](packages/compiler/src/zx/modules/project.zig) + [source_signature.zig](packages/compiler/src/zx/modules/source_signature.zig) `03b` 持久化 `sig_arena` 与空表面快路径）**：
    - 在 [project.zig](packages/compiler/src/zx/modules/project.zig) 持久化复用 `sig_arena`（`reset(256 << 10)`），消除 4,669 次跨模块内核页表析构分配；在 [source_signature.zig](packages/compiler/src/zx/modules/source_signature.zig) 跳过空 `type_delta`/`nominal_delta` 合并与空 `surface` 二次 facade 发布，削减 **`~8,961` 次缺页（`437,771 -> 428,810`）** 与 `03b_sigs_done` 耗时（`482 -> 452–457 ms`）。

## 2. 实测对比、测试与门禁结果

| 指标（冷 `main.json` · 空 `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |         Wave 184 (`bc3154d25`) |             Wave 185 干净 `stage2` |               变化 (`stage2` vs 基线) |
| --------------------------------------------------------------------------------- | -----------------------------: | ---------------------------------: | ------------------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                        |    `6.76s / 227 MB / 11.38 MB` |    **`6.63s / 229 MB / 11.38 MB`** |                     **`-0.13s` wall** |
| `ZXC_PROFILE=1` 冷墙钟 / 独立冷 `main`                                            |              `5.51s` / `5.51s` |          **`5.36s`** / **`5.35s`** |        **`-0.16s`（创仓内冷跑新低）** |
| `01_inputs_done` / `03b_sigs_done` / `05c1 #1`                                    | `320 ms` / `475 ms` / `946 ms` | **`232 ms` / `457 ms` / `882 ms`** |    **`-88 ms` / `-18 ms` / `-64 ms`** |
| `page reclaims`（冷 `main`）                                                      |              `436,864–437,771` |              **`428,810–429,576`** |               **`-8,000+` (`-2.0%`)** |
| `/usr/bin/time -l` `max_rss`（冷 `main`）                                         |               `222.7–224.2 MB` |                   `231.2–236.5 MB` | `+7–12 MB`（并发预读 Arena 尾槽容忍） |

- **逐字节等价校验**：干净 `stage2` 在空 `out+cache` 下的 `main.json` 全量输出与 `bc3154d25` 基线比对（排除 `.zxc-inputs` 自摘要后）零差异（`FINAL_DIFF_ZERO=PASS`）。
- **5 清单冷编译（干净 `stage2`，空 `out+cache`）**：`main`（`5.35s / 236.5 MB`）、`execution`（**`6.99s` / `488.1 MB`**，首次突破 7s，较 `7.16s` **`-0.17s`**）、`host`（**`0.28s`**, 较 `0.33s`）、`collections`（**`0.14s`**, 较 `0.19s`）、`growth`（**`0.21s`**, 较 `0.26s`）— **5/5 PASS**。
- **Tier 1 定向回归矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...`）**：
    - `packages/compiler` `zig build test` — PASS。
    - `packages/cli` `zig build test` — PASS。
    - `packages/test` Batch A (`test-midend-opt`、`test-rx-store-runtime`、`test-rx-state-app`、`test-type-validation`、`test-recursive-types`、`test-module-graphs` at `-j2`) 与 Batch B (`test-standard-json`、`test-slice-views`、`test-tagged-union`、`test-contracts` at `-j2`) — ALL PASS。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +271 -11 NET=+260`、`EFF_RX_ZX +0`、`unref=0`、`micro_wrap=0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`ptrCast=+0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。

## 3. 下一波聚焦方向（继续 `100x` 冷态耗时与 RSS 攻关）

1. **直接消解 `05c` 第 2/3/4/5 轮 `prepare_summaries.rx` 全量重置（直削 `~350–400 ms`）**：
    - 本波探针清晰证实：`Settle #2`（`243ms`）及 `Settle #3–5`（各 `60ms`）仍扫过 `11,577+` 个体，根源就是 [prepare_summaries.rx](packages/genz/src/analysis/uniqueness/work/round/prepare_summaries.rx) 每轮重启时将全表 `guarantees` 重置为 `All` 并触发 `cold_revise` 全量标脏；下波改为仅重置受本轮 `Demand` 新增长影响的增量闭包子集（或保留已收敛体摘要）。
2. **`03e_compile_done`（`1,372 ms`）、`06b_funcs_done`（`714 ms`）与 `03b` 并行/批处理**：
    - 剖析 `03e`（`ahead.exec` + `pubZX` + `+231 MB` 峰值）与 `06b`（`gen=637ms`）并进一步压缩冷态 `max_rss`（`229–236 MB -> <= 150 MB`）及 `main` 冷墙钟（`5.35s -> <= 3s`），随后推进 `469` 共享模块去重、`Phase C1+C2` 与 `Stage 4` 余项。
