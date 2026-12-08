# Wave 189 收口记录（Tier 1 · 跨分区 `callThread` 状态布局签名解锁与 `N=8` / `N=12` 均衡分区压测）

> 基线：`9276d2c9c`（Wave 188 / `Phase B2` Part 15）· 固定 `stage0`：`.zig-cache/verification-tmp/w188-stage2/bin/zxc-bootstrap`（未变动；保留 `stage2c-clean-stage2`）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波代码改动（单一聚焦轨道：跨分区 `callThread` 变体与 `StateLayout` 签名完备性）

- **[unit_meta/model.zx](../../../packages/compiler/src/backends/facade/unit_meta/model.zx)、[unit_meta/prepare.zx](../../../packages/compiler/src/backends/facade/unit_meta/prepare.zx)、[attach_meta.zx](../../../packages/compiler/src/backends/zig/function_files/attach_meta.zx)、[modules.zig](../../../packages/compiler/src/backends/zig/modules.zig)**：在函数文件元数据管线注入 `batch.thread_needed`（`has_thread = is_value && no_native && idx < thread.length && thread[idx]`），将 `variant` 编码扩展至 `5..7`（覆盖 `call+callThread`、`callValue+callThread`、`call+callValue+callThread`），使依赖扫面 `variants_by_name` 与分区存根/内联导出列表完整覆盖 `callThread`。
- **[execute/run.zx](../../../packages/genz/src/analysis/functions/signature/execute/run.zx)、[module/model.zx](../../../packages/genz/src/analysis/functions/signature/module/model.zx)、[parameters.zx](../../../packages/genz/src/analysis/functions/signature/module/parameters.zx)、[members.zx](../../../packages/genz/src/analysis/functions/signature/module/members.zx)、[signature/model.zx](../../../packages/genz/src/analysis/module/workflow/execute/signature/model.zx)、[prototype_input.zx](../../../packages/genz/src/analysis/module/workflow/execute/signature/prototype_input.zx)、[prototype_thread.rx](../../../packages/genz/src/analysis/module/workflow/execute/signature/prototype_thread.rx)、[prototype.rx](../../../packages/genz/src/analysis/module/workflow/execute/signature/prototype.rx)、[genz/src/zx/modules.zig](../../../packages/genz/src/zx/modules.zig)、[library.zig](../../../packages/compiler/src/backends/zig/library.zig)**：在 `LowerModuleSignatures` 接入 `thread_needed: bool[]`，新增 `prototype_thread.rx` 路由并为跨分区 `callThread` 生成对应成员签名类型。
- **[resolve_types.zx](../../../packages/genz/src/analysis/functions/body/execute/resolve_types.zx) & [prototype_thread.rx](../../../packages/genz/src/analysis/module/workflow/execute/signature/prototype_thread.rx)**：修复 `LowerModuleSignatures` 在全局 `Lower.state_active == false` 下为 `in.thread` 硬编码 `StoredType.Layout` 导致与函数体（`.OpenView` 启用 `state_active = true` -> `StoredType.StateLayout`）签名类型指针错配的问题；`prototype_thread.rx` 接入 `value_mode/plan` 传入 `$ctx.plan.enter` 与 `$ctx.plan.value_output`，`resolve_types.zx` 在 `in.thread` 分支改为按 `active ? StoredType.StateLayout : StoredType.Layout` 解析。

## 2. `N=4 / N=8 / N=12` 全冷 `bin/zxc-bootstrap` 实测、分区均衡度与门禁结果

| 配置（空 `--cache-dir`，`-Doptimize=ReleaseSmall`）   | 全冷墙钟 (`real`) | 分区编译阶段（`partition` / `exec-partition`） | 单步大头 (`compile exe zxc-bootstrap`) | 全链路 `max_rss`（`/usr/bin/time -l`） | `bin` 体积 |
| :---------------------------------------------------- | ----------------: | ---------------------------------------------: | -------------------------------------: | -------------------------------------: | ---------: |
| `N=4`（Wave 188 `w188-stage2`）                       |          `71.23s` |                                ~`17s` / ~`18s` |                             `17s / 1G` |          `1,200,472,064 B` (`1.20 GB`) | `11.88 MB` |
| `N=8`（Wave 189 `w189-stage2-p8`）                    |      **`58.81s`** |                         均衡 `4.78–5.55 MB`/片 |                     `compile exe` 主导 |          `1,213,743,104 B` (`1.21 GB`) | `12.30 MB` |
| `N=12`（Wave 189 `w189-stage2-p12`，`--summary all`） |      **`54.32s`** |                                **`9s` / `9s`** |                 **`17s / MaxRSS: 1G`** |          `1,209,352,192 B` (`1.21 GB`) |          — |

- **`N=8` 分区字节均衡（16 分片全过，`main` 8 片 + `execution` 8 片）**：
    - `main`：`4.78 / 4.91 / 5.04 / 5.18 / 4.85 / 4.91 / 5.13 / 4.95 MB`（`596 / 505 / 575 / 780 / 639 / 478 / 609 / 503` 文件）；
    - `execution`：`5.06 / 5.23 / 5.06 / 5.48 / 5.28 / 5.49 / 5.55 / 5.44 MB`（`671 / 608 / 446 / 593 / 540 / 663 / 694 / 722` 文件）。
- **`smoke_stage1.py`**：
    - `w189-stage1`：`wall=6.53s max_rss=236MB bin=11.88MB`（`STAGE1_SMOKE=PASS`）；
    - `w189-stage2-p8`：`wall=5.93s max_rss=235MB bin=12.30MB`（`STAGE1_SMOKE=PASS`）。
- **关键架构诊断收获（彻底定位 `1.20 GB` RSS 天花板真因）**：
    - 此前 `N=8` 在 `execution-partition-objects` 中途报错退出时进程树峰值仅为 **`644,087,808 B`（`614.2 MiB`）**；全链路打通后完整 `/usr/bin/time -l` 为 `1.21 GB`，`--summary all` 明确证实：**8/12 分片并发 `partition-objects` 已把前端生成与分片 `.o` 压至 `9s`、单进程峰值远低于 `1 GB`，当前 `1.20–1.21 GB` 唯一峰值与 `17s` 单步大头完全集中在末尾 `compile exe zxc-bootstrap`！**
- **Tier 1 回归测试（以 `w189-stage2-p8` 为 `-Dstage0`）**：
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=8` — **PASS**（`COMPILER_P8=PASS`）；
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4` — **PASS**（`COMPILER_P4=PASS`）；
    - `packages/compiler` `zig build test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=0` — **PASS**（`COMPILER_RX_P0=PASS`）；
    - `packages/cli` `zig build` + `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4` — **PASS**（`CLI_BUILD=PASS`、`CLI_TEST=PASS`）。
- **治理与规则门禁**：`audit_wave.py --diagnosis-gate --check-serve` 与 `check_repo_rules.py --files --base HEAD --check-serve` 全绿（详见后续汇报）。

## 3. 下一波高杠杆靶标（Wave 190）

1. **直击 `1.21 GB / 17s` 唯一瓶颈：`compile exe zxc-bootstrap` 拆出与共享去重**：
    - 将剩余未分区 `.io`（`2` 入口）或 `compiler`/`rx`/`rx_analysis`/`frontend` 中由 `.io` / `main` / `execution` 重复引入的 `1,075` 共享模块（`11.43 MB`）与 `types.zig`/`types/`（`9.06 MB` + `11.52 MB`）拆解/去重或并入可缓存静态库/分区 `.o`，直接把 `compile exe zxc-bootstrap` 的 `1.21 GB / 17s` 打穿至 `<= 600–700 MB`。
2. **继续压缩用户冷构建 `zxc build calc.zx`（当前冷态 `6.23s / 313 MiB`，A/B 实测已精确拆解为：`cold unpack only = 4.92s / 247 MiB` vs `cold zig_global only = 1.43s / 314 MiB` vs `warm = 0.75s / 248 MiB`）**：
    - `zxc build` 的 **78% 冷耗时（`4.17s / 4.92s`）来自首次冷解包嵌入式 `zig-macos.tar.xz`（`4.92s - 0.75s`）**！在 `cli` 编译打包/解包格式替换为 `tar.zst`（或原生并发解包/直读），有望把冷态 `zxc build calc.zx` 墙钟从 `5.6–6.2s` 一举压到 `~1.5–2.0s`。
