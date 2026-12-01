# Wave 137 自举收口（已验收 · Tier 2 里程碑全验）

| IDEA          | 本波验收                                                                                                                                                                                                                            |
| ------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 优化冷生成分配开销将总 CPU 压回 17.30 秒内，并大步迁移 CLI、Compiler、Genz 的核心与辅助模块，完成九个生产 Zig 文件物理退役。                                                                                                        |
| Data · 证据   | Git 基线 `7cb684c9a`、Wave 136 Stage 2、八份构建清单、三阶段产物、三轮交错冷基准、十项串行回归与 `audit_wave.py --wave-gate` 输出。                                                                                                 |
| Edges · 边界  | 保持 ABI、借用与 Store 授权边界。满足 `PROD_ZIG_NET <= -1,000`、`RATIO <= 0.25`、`MAX_SINGLE <= 50`、`SEED_NET <= 0`、`EFF_RX_ZX >= +3,000`、`DEL_FILES >= 2`，受保护目录零差异，冷生成总 CPU `<= 17.30s` 且峰值 RSS `< 1.75 GiB`。 |
| Answer · 验收 | 全部门禁与十项串行套件通过；Stage 1/2/3 与八份清单 20,864 个重生成 Zig 文件逐字节一致；冷 `main` 总 CPU 中位数降至 `17.19s`（达标），峰值 RSS `1,769,144,320 B`（`1.648 GiB`）。                                                    |

## 集成

- **冷生成分配路径优化**：`packages/compiler/src/rx/analysis/program/statements.zig` 改用模块级 `scratch_backing` 并复用 `lowerBody` 的调用分配器，消除逐模块 `page_allocator` 映射与 arena 拆建成本，将冷 `main` 总 CPU 中位数压低至 `17.19s`（较同场 Wave 136 降 `0.07s`，低于 `17.30s` 目标 `0.11s`）。
- **物理退役 9 个生产 `.zig` 文件**：彻底迁空并删除 `cli/configuration/root.zig`、`cli/rx/type_sources.zig`、`package/graph.zig`、`package/manifest/write.zig` 以及 `genz/zx/iteration_value/{buffer,list,mutation,projection,transfer}_seed.zig`；同步合并重构 `cli/rx/checking/store` 与 `cli/rx/preparation` 陈旧碎片（清理 10 个冗余 `.rx` 并新建 121 个无冗余引用 RX/ZX 模块）。
- **大块手写 Zig 削减**：重点收口 `compiler/zx/ir/compare/{function,initializer}.zig`、`compiler/backends/zig/{output,library}.zig`、`genz/zx/{entry,scope/reuse,iteration_value/root,iteration/fields/root}.zig`、`genz/zx/state_value/{ownership,element_emission,conversion,list,root}.zig` 与 `cli/project/scopes/state.zig`、`cli/package/store.zig`。
- **迭代与分层验收规则升级**：开启 `CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=fast`、`CODEX_CONCURRENT=6`），并在 `AGENTS.md` 与 `skills/codex-executor/{ORCHESTRATOR,RULES}.md` 落地 **Tier 1 快迭代常规波（3–5 分钟） + 每 5 波 Tier 2 里程碑全验** 策略，减少常规波重复构建开销。

## 静态与治理审计

`git diff --check` 通过；83 个改动/新增 Zig 文件全部通过 `zig ast-check`；392/392 个改动/新增 RX/ZX 文件（非 `docs/`）逐一通过 `zxc fmt --check` 与 `zxc lint`。`audit_wave.py --base HEAD --wave-gate --check-serve` 返回 **`AUDIT=PASS POW=PASS`**。

| 指标                                                 |                                                                        Wave 136 → Wave 137 |
| ---------------------------------------------------- | -----------------------------------------------------------------------------------------: |
| 生产 Zig 新增 / 删除 / 净变 / 增删比                 |                                     `+1,050` / `−4,264` / `−3,214` / `0.2462`（`<= 0.25`） |
| 单文件最大 Zig 净增 / `seed` 净变 / 物理删除生产文件 |                               `+20`（`genz/zx/module/execution/frame.zig`） / `−434` / `9` |
| 新增生产 Zig 文件 / 有效 RX·ZX 净增                  | `0` / `+3,092`（原始 `+7,911 / −3,773` 净增 `+4,138`，新建 `121`，无引用 `0`，微包装 `0`） |
| CLI / Compiler / Genz 生产 Zig 净变                  |                                                                 `−927` / `−594` / `−1,693` |
| `@ptrCast` diff 净变 / `anyopaque`                   |                                                                `−28`（`+13 / −41`） / `59` |
| `mutable_opaque` / `opaque` 类型声明                 |                                                                          `2 / 1` → `2 / 1` |
| 业务 `.d.zx` 声明 / 含 `std` 声明 / 声明文件总数     |                                                          `51 / 241 / 83` → `53 / 243 / 83` |
| RX `host.*` / ZX `U32Buffer`                         |                                                                          `0 / 0` → `0 / 0` |
| `.store.rx`（其中非 CLI）                            |                                                                `132（102）` → `132（104）` |
| `void` ZX（授权 setter / 纯校验 / 越界）             |                                                  `155 / 1 / 0` → `159 / 1 / 0`（共 `160`） |
| 原子读取 / `memory_writes` / `column_writes` / Arena |                                                          `8 / 0 / 0 / 0` → `8 / 0 / 0 / 0` |
| Compiler 独立生成入口（八份清单按名称去重）          |                                                                              `546` → `537` |

| 包       | `src` `@ptrCast`（diff 净变） | `anyopaque` | `mutable_opaque` | `opaque` | 业务 / Std 声明 | 声明文件 | Store | `void` 授权 / 校验 / 越界 | 原子读取 |
| -------- | ----------------------------: | ----------: | ---------------: | -------: | --------------: | -------: | ----: | ------------------------: | -------: |
| CLI      |                 `36`（`−10`） |           0 |                0 |        0 |        `11` / 0 |       22 |    28 |              `36` / 0 / 0 |        0 |
| Compiler |                 `405`（`−3`） |           2 |                0 |        0 |           0 / 0 |        6 |    73 |              `68` / 0 / 0 |        0 |
| Genz     |                `180`（`−15`） |          10 |                2 |        0 |         `6` / 0 |       22 |    30 |              `54` / 1 / 0 |        8 |
| Core     |                          `47` |          46 |                0 |        1 |        `36` / 0 |       10 |     0 |                 0 / 0 / 0 |        0 |
| Pkgs     |                          `16` |           0 |                0 |        0 |           0 / 0 |        0 |     1 |               `1` / 0 / 0 |        0 |
| Std      |                           `3` |           1 |                0 |        0 |       0 / `190` |       23 |     0 |                 0 / 0 / 0 |        0 |

> 注：CLI `.d.zx` 新增的 2 处声明分别为 `archive/extract/host.d.zx` 的 `renameStaging`（纯文件重命名 I/O 包装）与 `workspace/host.d.zx` 的 `scanManifestLayout`（C libyaml 布局扫描解耦），均无 `mutable_opaque` 或只读 getter 越界；受保护目录 `packages/genz/src/analysis/uniqueness/atomic` 零改动；`SERVE_PROCS=0`。

## 三阶段与 ABI

ReleaseSmall 四分区 Stage 1、Stage 2、Stage 3 均通过 29/29 步。每阶段前清空独立 Compiler 构建缓存；Stage 1 启动 Stage 2 前完成 30 秒限时 `main` 冒烟探活。

| 引导器                             | SHA-256                                                            |
| ---------------------------------- | ------------------------------------------------------------------ |
| Wave 136 Stage 2                   | `6ff3544eb4cbfde2eb2f633af02f1935731447d3a9c5c1f025343928eace3db5` |
| Wave 137 Stage 1、Stage 2、Stage 3 | `9c28d32753f13a4ee54c2dbf9fbf6a7432c395ce58b8b9bd2ed16772a85bdb4e` |

Stage 1 == Stage 2 == Stage 3 二进制完全一致。八份构建清单与标准 ABI 共输出 20,864 个 Zig 文件，三阶段逐字节一致，汇总 SHA-256 为 `1e0283809a59133dcd08977dfcf8e4f330885eefb31e74f2562e88e09e9910fa`（Stage 2 与 Stage 3 的 `.zxc-files`、`.zxc-inputs` 亦逐字节一致）。

| 清单                       | Zig 文件数 | 文件哈希清单的 SHA-256                                             |
| -------------------------- | ---------: | ------------------------------------------------------------------ |
| `collections`              |        131 | `93825e87ea1d1b2fa886ef26edbc2aff2132241d3265128ce5faf331ba689acf` |
| `constant_seed`            |         63 | `de426a47fd86c70ade20016d1ccb75ddd14599dda518c1b144b44227e72b1dc2` |
| `execution`                |      9,489 | `32dc4b301803b5b56d1e67ae14083761a073c7c6207acd05b0a23a317f2d792b` |
| `growth`                   |        327 | `1af912208bc75af46abb0a7fdcbef6a25b041cd69080b5c219d51461652c2f14` |
| `host`                     |        424 | `b339d79826a92f725418e84318345223a8a81bae44934fa0cb35fef4a8f67a24` |
| `main`                     |     10,357 | `e5a06c70fd66264fe95aa3da0d79d00904232bd35ff1c9999e618d1b50248109` |
| `partition_seed`           |         35 | `0ada81ee6a4cf2e28775138014341c5f6cd9d22f82b821abe8f1e85b56400123` |
| `snapshot_seed`            |         37 | `284b0f4c7ea69df61f6d5ee00eac3a1fd7cb756fa9884888ffc53bbae2f388f7` |
| `standard_abi`（文件本体） |          1 | `21a42949e6b64c9ddb05146237fa3bd2bb16f4d98355b50a138018d6059404ff` |

## 冷 `main` 基准

Wave 136 与 Wave 137 的 Stage 2 交错生成同一份四分区 `main`，每次清缓存冷跑（`/usr/bin/time -l`）。

|   轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| -----: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|      1 | Wave 136 |       4.59 |          14.51 |           2.72 |        17.23 | 1,765,392,384 |
|      1 | Wave 137 |       4.71 |          14.54 |           2.63 |        17.17 | 1,733,148,672 |
|      2 | Wave 137 |       4.66 |          14.55 |           2.64 |        17.19 | 1,769,144,320 |
|      2 | Wave 136 |       4.64 |          14.59 |           2.67 |        17.26 | 1,727,250,432 |
|      3 | Wave 136 |       4.77 |          14.65 |           2.84 |        17.49 | 1,765,720,064 |
|      3 | Wave 137 |       4.74 |          14.59 |           2.74 |        17.33 | 1,772,240,896 |
| 中位数 | Wave 136 |       4.64 |          14.59 |           2.72 |        17.26 | 1,765,392,384 |
| 中位数 | Wave 137 |       4.71 |          14.55 |           2.64 |        17.19 | 1,769,144,320 |

总 CPU 中位数 `17.19s`（较同场 Wave 136 降 `0.07s`，低于 `17.30s` 目标 `0.11s`，低于 `17.59s` 硬红线 `0.40s`）；峰值 RSS 中位数 `1,769,144,320 B`（`1.648 GiB`，最大 `1,772,240,896 B`，远低于 `< 1.75 GiB` = `1,879,048,192 B`）。6 次运行均精确输出 `10,357` 个 Zig 文件（0 增 / 0 删 / 0 改，SHA-256 `e5a06c70fd66264fe95aa3da0d79d00904232bd35ff1c9999e618d1b50248109`）。

## 串行回归

|  顺序 | 命令与配置                                              | 实测                                               |
| ----: | ------------------------------------------------------- | -------------------------------------------------- |
|    根 | 根 `zig build`，ReleaseSafe，Stage 2，四分区            | 74/74 步                                           |
|     1 | Compiler `zig build`，ReleaseSafe，空 `stage0`          | 41/41 步                                           |
|     2 | Compiler `zig build test`，ReleaseSafe，Stage 2，四分区 | 33/33 步，372/372 项                               |
|     3 | Pkgs `zig build`，ReleaseSafe，Stage 2，四分区          | 7/7 步                                             |
|     4 | CLI `zig build test`，ReleaseSafe，Stage 2，四分区      | 104/104 步，34/34 项（零泄漏）                     |
|     5 | CLI `zig build`，ReleaseSmall，Stage 2，四分区          | 75/75 步，格式与 lint 复验 392/392                 |
|     6 | `test-verification`，ReleaseSafe，Stage 2（零分区）     | 72/72 步，公开入口 8/8、枚举 74/74、CLI 场景 20/20 |
| Store | `test-rx-store-loop`，ReleaseSafe，Stage 2              | 75/75 步，13 项 Zig 测试及 1 个 CLI 场景           |
| Store | `test-rx-memory-state`，ReleaseSafe，Stage 2            | 43/43 步，36 项 Zig 测试                           |
| Store | `test-store-reclamation`，ReleaseSafe，Stage 2          | 37/37 步，27 项 Zig 测试                           |

全部 10 项构建与测试零失败、零跳过、零泄漏。

## 产物与交接

清理 `wave135`、`wave136` 及 `wave137` 中除 `stage2` 外的临时目录（保留 `/tmp/codex-executor-runs` 不动）；`.zig-cache/.cleanup-keep` 仅钉选 `.zig-cache/verification-tmp/wave137/stage2/bin/zxc-bootstrap`。复测固定引导器 `--standard-abi` SHA-256 为 `21a42949e6b64c9ddb05146237fa3bd2bb16f4d98355b50a138018d6059404ff`，确认 `SERVE_PROCS=0` 与零活跃 Codex 槽位。环境：Darwin arm64，Zig 0.17.1，Git 基线 `7cb684c9a`。
