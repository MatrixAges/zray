# Wave 142（Tier 2 里程碑 · 已验收）

> 对应迁移波次：`Wave 142`（基于 `master@ae3d1008d` / Wave 141，Pinned Stage 0 `.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap`）
>
> 收口状态：**Tier 2 里程碑全量验收通过，Stage 2 已钉选为最新固定引导器**（`.zig-cache/verification-tmp/wave142/stage2/bin/zxc-bootstrap`）。

---

## 1. 门禁与存量统计（`audit_wave.py` & `inventory.py`）

- `audit_wave.py --base HEAD --wave-gate --check-serve`：**`AUDIT=PASS POW=PASS`**
    - `FILES_ZIG=129`
    - `PROD_ZIG: +2835 -4040 NET=-1205 RATIO=0.7017 DEL_FILES=9`
    - `MAX_SINGLE: +49 (packages/cli/src/cli/project.zig) CAP<=50`
    - `SEED_NET: -3`
    - `EFF_RX_ZX: +2217 (eff +4456/-2239, raw +6836/-4635 net +2201, new_files=69, unref=0, micro_wrap=0)`
    - `GOV: ptrCast=-23(+21/-44) bad_mem=0 zig_imp=0 std_opaque=0 op_switch_warn=8 prot_empty=True diff_check=ok serve_procs=0`
- 静态检查：`fmt 528/528`，`lint 528/528`，`publish.zig` `zig ast-check` 通过（前序 Batch `.zig` 116/116 `ast-check` 通过）。
- 存量清点（`inventory.py`）：
    - 全仓非 seed 生产 `.zig`：`395 -> 387` 个文件，`102,539 -> 101,333` 行（`cli 34 / 6,816`、`compiler 131 / 46,716`、`core 35 / 6,879`、`dsl 11 / 1,282`、`genz 78 / 16,596`、`lint 2 / 999`、`napi 7 / 423`、`pkgs 2 / 243`、`std 87 / 21,379`）
    - `.d.zx` 声明：`244 -> 243`（非 fixture/std 业务声明 `54 -> 53`，移除 `packages/genz/src/ast/rows/write_values.d.zx` 的 `publishCollectionElement`）
    - `<Store>`：`131 -> 127` 个 `.store.rx`（非 `cli` `102 -> 98`），`<Store>` 标签 `510 -> 508`
    - `mutable_opaque=2`（均在 `genz`），`opaque=1`（`core`），`atomic_reads=8`（`genz`），`void_setter=165`，`void_non_setter=1`（`genz/src/analysis/node_headers/block/validate.zx`）

---

## 2. 本波迁移与关键收口事项

1. **三子系统端到端迁移与整文件物理删除（9 个生产 `.zig` 文件）**：
    - `compiler` 语义/模块诊断与编排子系统收口，`compiler` `.store.rx` 合并收束（`70 -> 67`）并净删非 seed `.zig` `402` 行。
    - `genz` 唯一性分析与输出生成迁移，删除 `publishCollectionElement` `.d.zx` 桥并净删 `6` 个非 seed `.zig` 文件（`84 -> 78`）。
    - `cli` 命令分发、工作区构建与包元数据/发布链条迁入 RX/ZX，净删 `2` 个非 seed `.zig` 文件（`36 -> 34`）。
2. **性能回归根因定位与根治（11.95 GB RSS / 4.21s → 1.52 GB RSS / 16.59s CPU）**：
    - **暂存内存回弹**：`visit_step.rx` 暂存作用域分配未及时随步释放导致冷 `main` RSS 飙升至 `11.95 GB`，修复后降至 `1.52 GB`（较 Wave 138 下降 `181.8 MB`）。
    - **Swarm 3 路并行收口**：
        - **`perf-body`**：恢复 `packages/genz/src/analysis/uniqueness/function/{levels/model.zx, visit/{model.zx, context.zx, execute.rx}}` 的 `*const Body` 指针传递，`Body` 直接持有 `growth: GrowthSnapshot`，消除每步结构体展开拷贝。
        - **`perf-pool`**：替换 `packages/genz/src/zx/uniqueness/ahead.zig` 中的 `std.Io.Queue(u32)` 与 `global_single_threaded.io()` 为有界无锁原子 `Ring`（`capacity=256`，`spins=2000`），并清除 `ahead.zig`、`row_output.zig`、`program/{driver.zig, visits.zig}` 中全部临时 `diag_*`/`UNIQ_DIAG` 计时代码。
3. **生成标识符与模块文件名短哈希化（`64 hex -> 16 hex`）**：
    - **`short-hash`**：在不改变 SHA-256 缓存键、manifest 签名与内部构建校验的前提下，将生成的 Zig 标识符与模块文件名哈希从 `64` 位十六进制（32B）收敛为 `16` 位小写十六进制（SHA-256 前 8 字节），覆盖 `zxc_module_<hash>`、`zx_type_<hash>`、`value_<hash>`、`zx_weaken_<hash>`、`public_<hash>`、`zxc_store_initial_<hash>`、`library_native_<hash>`（涉及 `genz` `names/`、`types/state/`、`ownership/helper/name/`、`compiler` `publication/`、`store_initializers/`、`modules/compiled/` 与 `packages/test/tests/library*` 断言）。
4. **修复 `packages/cli/src/cli/library/publish.zig` 导出名覆盖缺陷（0 净行）**：
    - `ModuleColumns.init` 为 `public` 传入独立 `(name, basename, dependencies, rows)`，修复 `.names` 误用 `file.name`（`public_<hash>`）覆盖包导出名（如 `.`、`./negate`）的问题，使 `test-library-publish` 全数通过。

---

## 3. Clean 3-Stage Fixed Point & 3-Stage Parity Verification

### 3.1 Clean 3-Stage `ReleaseSmall` Fixed Point

- Stage 0（pinned）：`.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap`（SHA-256 `011601163d11fec70e4319cbe2761e1e92228dde2fbafad3f31e40f79d7c32ec`，生成 64 hex 哈希）
- Stage 1：SHA-256 `aff5da85170c2fd714f83cfd62b7e7c753cb00aee20fe5caec5feb5a8c91a41b`（单 `main.json` 30s 冒烟通过：`infer 1567ms, emit 2327ms, write 326ms`，`5.61 real, 14.08 user, 2.60 sys`）
- Stage 2：SHA-256 `0478373f250a87c66e0f1518f05059c932dd99e49e500cf89d87fdda31b4ddef`
- Stage 3：SHA-256 `0478373f250a87c66e0f1518f05059c932dd99e49e500cf89d87fdda31b4ddef`
- 结论：**`stage2 == stage3`**（自编译零差动不动点成立；因 Stage 0 仍发射 64 hex 哈希而 Stage 1 起切换为 16 hex 哈希，预期仅 `stage1 != stage2`）。

### 3.2 `parity.py`（8 清单 + `cli_source` + `standard_abi`）

`stage1 == stage2 == stage3` 全量逐字节一致：`PARITY_EXACT 4efc3ae6530ecf9c0b97072436a2df56d51bce4d8974e8cb5749e495db84ddb1`

| 工件集合         | 文件数 | SHA-256（Stage 1 / 2 / 3 一致）                                    |
| :--------------- | -----: | :----------------------------------------------------------------- |
| `collections`    |     61 | `12cfbcff7ed51dd1a2457d77836e864ada484ca22cd154226a828da73158e130` |
| `constant_seed`  |     28 | `ab1fb883a4e9d2a5065b3cdf94c3c89fb8913d37fdd75fb36d49caf5c109a71c` |
| `execution`      |  5,132 | `3f863f3004b2b18c7e4a35cb3a17b39367920d470034c771e647f6b729884c47` |
| `growth`         |    118 | `88307202b1ff14353dfaa28f11c3f57c2fea36598117e9699ff300fd1986ce83` |
| `host`           |    198 | `398c4365cea982102513fcf6ae6266ade91cb1d15da3821fdb04f69a730b1546` |
| `main`           | 10,146 | `6b883f0b7ff9e4d964eddce950bacb81ff074023ceeb6302ae45d7357e7019cc` |
| `partition_seed` |     14 | `e74efe643787c8d10a8b1fdab04b922941167f8c71b364c8391781b2baba932a` |
| `snapshot_seed`  |     16 | `0bd8847818aff7f956696443449a2e98e8ff7faf937e67c79c6fcb610c2f0fe0` |
| `cli_source`     |  1,905 | `0a32f8d1f710f6a57d65a37ae89de3b3b8e5824ac7f8c916bbf723e5a980d2b3` |
| `standard_abi`   |      1 | `df0770d9a96a371fb0d32b9d4b18076fd37dbecc5a81e92074a65b5fc9415531` |

---

## 4. Cold `main` Interleaved Benchmark（`benchmark.py`）

3 轮无竞争交错冷 `main`（均指向 Wave 142 改动后的 `main.json` / 清缓存生成目录）：

|   轮次   | 对照版本             |        墙钟 |         User |         Sys |     CPU 总计 |               Max RSS | 输出文件数 |
| :------: | :------------------- | ----------: | -----------: | ----------: | -----------: | --------------------: | ---------: |
|    R1    | Wave 138 Stage 2     |     `4.85s` |     `15.08s` |     `2.64s` |     `17.72s` |     `1,701,707,776 B` |     10,116 |
|    R1    | Wave 142 Stage 2     |     `4.62s` |     `14.01s` |     `2.61s` |     `16.62s` |     `1,521,909,760 B` |     10,146 |
|    R2    | Wave 142 Stage 2     |     `4.70s` |     `14.05s` |     `2.52s` |     `16.57s` |     `1,527,431,168 B` |     10,146 |
|    R2    | Wave 138 Stage 2     |     `4.82s` |     `15.01s` |     `2.64s` |     `17.65s` |     `1,703,739,392 B` |     10,116 |
|    R3    | Wave 138 Stage 2     |     `4.92s` |     `15.15s` |     `2.81s` |     `17.96s` |     `1,706,573,824 B` |     10,116 |
|    R3    | Wave 142 Stage 2     |     `4.69s` |     `13.97s` |     `2.62s` |     `16.59s` |     `1,521,958,912 B` |     10,146 |
| **中位** | **Wave 138 Stage 2** | **`4.85s`** | **`15.08s`** | **`2.64s`** | **`17.72s`** | **`1,703,739,392 B`** | **10,116** |
| **中位** | **Wave 142 Stage 2** | **`4.69s`** | **`14.01s`** | **`2.61s`** | **`16.59s`** | **`1,521,958,912 B`** | **10,146** |

- 交错实测变化：墙钟 **`-0.16s`**，CPU **`-1.13s`**，RSS **`-181.8 MB`**
- 相对 Wave 80 固定可比基线：`wall=+1.68s, cpu=+2.00s`
- 相对 Wave 137 锚点：`wall=-0.02s, cpu=-0.60s`（全面达标并优于前序里程碑）

---

## 5. 全量回归验证结果

| 套件                                | 结果                            | 备注                                                                                                                            |
| :---------------------------------- | :------------------------------ | :------------------------------------------------------------------------------------------------------------------------------ |
| 1. `root`（`zig build`）            | **74/74 steps**                 | `publish.zig` 修复后复用缓存复验通过                                                                                            |
| 2. `seed`（`stage0=""` `compiler`） | **43/43 steps**                 | 零阶段种子构建通过                                                                                                              |
| 3. `compiler` `zig build test`      | **33/33 steps · 372/372 tests** | 全部通过                                                                                                                        |
| 4. `pkgs` `zig build`               | **7/7 steps**                   | 全部通过                                                                                                                        |
| 5. `cli` `zig build test`           | **104/104 steps · 34/34 tests** | 全量 run；`publish.zig` 修复后复验 `104/104` steps（其中未缓存 `zx-runtime-tests` `30/30` 通过、`zx-store-tests` 缓存复用通过） |
| 6. `cli` `ReleaseSmall`             | **75/75 steps**                 | `publish.zig` 修复后复验通过                                                                                                    |
| 7. `fmt` & `lint`（Wave 142 `cli`） | **528/528 · 528/528**           | `publish.zig` 修复后复验通过                                                                                                    |
| 8. `test-verification`              | **72/72 steps**                 | 全部通过                                                                                                                        |
| 9. `test-rx-store-loop`             | **75/75 steps**                 | 全部通过                                                                                                                        |
| 10. `test-rx-memory-state`          | **43/43 steps**                 | 全部通过                                                                                                                        |
| 11. `test-store-reclamation`        | **37/37 steps**                 | 全部通过                                                                                                                        |
| 12. `test-library-publish`          | **11/11 suites passed**         | `publish.zig` 修复后全部通过                                                                                                    |
