# zray 分包自举诊断与执行计划总览

> 基线版本：`4a1a0c5a`（2026-11-25）· 上位诊断报告：[自举进度诊断和指导报告.md](自举进度诊断和指导报告.md) · 越界专项台账：[越界写法治理清单.md](越界写法治理清单.md) · 验收终局标准：[自举完成标准.md](../../rules/自举完成标准.md) · 工程执行方法：[WAY.md](../../WAY.md)
> 本目录为 `packages/` 下所有与编译器自举及外部边界相关的模块/包建立**一包一档**的诊断与大步执行计划，用于替代过去“每 16 分钟微切片 + 乒乓跳板 + 单行净减”的低效推进方式。

---

## 一、全仓 12 个包自举现状总账（`HEAD 4a1a0c5a`）

| 包         | 角色定位                                 |                             非 seed Zig（`src`/快照） |       seed Zig |  `build` Zig |        RX / ZX | `.d.zx`（文件 / 函数） | `@ptrCast`/`anyopaque` | `@constCast` | 独立计划         |
| ---------- | ---------------------------------------- | ----------------------------------------------------: | -------------: | -----------: | -------------: | ---------------------: | ---------------------: | -----------: | ---------------- |
| `core`     | 共享 IR 表契约与内存原语                 |                                          89f / 9,066L |              0 |            0 |       4f / 88L |         267f / 10,351L |         17f / 341 函数 |          564 | 36               | [core.md](core.md)         |
| `dsl`      | XML 解析与语法组合底层库                 |                 13f / 1,453L（含 `examples`/`build`） |              0 |          30L |          0 / 0 |                  0 / 0 |                      0 |            0 | [dsl.md](dsl.md) |
| `std`      | 应用标准库与平台原语                     |         88f / 20,930L（含 1.63 万行 Unicode/IDNA 表） |              0 |            0 |          0 / 0 |         22f / 199 函数 |                     36 |            3 | [std.md](std.md) |
| `lint`     | 代码风格与结构检查器                     |     39f / 5,324L（`src` 1,808L + `bootstrap` 3,456L） |              0 |          72L |     11f / 298L |           36f / 1,699L |                      0 |           12 | 15               | [lint.md](lint.md)         |
| `pkgs`     | 包清单、依赖图与锁校验                   |                              13f / 968L（`src` 903L） |              0 |          66L |      6f / 296L |           77f / 3,713L |                      0 |           53 | 0                | [pkgs.md](pkgs.md)         |
| `genz`     | IR 唯一性/所有权分析与 Zig 代码生成      |                                        400f / 35,150L | 164f / 12,644L |            0 | 556f / 19,823L |      2,981f / 146,375L |         27f / 534 函数 |        1,288 | 61               | [genz.md](genz.md)         |
| `compiler` | 前端解析、主分析、项目联结、缓存与后端   | 823f / 77,642L（`src` 66,500L + `bootstrap` 10,990L） |  101f / 8,288L | 39f / 5,704L | 689f / 26,603L |      3,301f / 150,426L |         28f / 653 函数 |        2,434 | 165              | [compiler.md](compiler.md) |
| `cli`      | CLI 命令、构建驱动、`watch` 与工具链宿主 |                                        176f / 15,914L |              0 | 11f / 1,043L |  181f / 6,338L |         442f / 14,438L |         30f / 764 函数 |          989 | 17               | [cli.md](cli.md)           |
| `napi`     | Node N-API C-ABI 绑定运行桥              |                           8f / 438L（含 `build.zig`） |              0 |          16L |          0 / 0 |                  0 / 0 |                      0 |           16 | 0                | [napi.md](napi.md)         |

### 3 个外围/非编译器运行包（不列入自举迁移对象）

| 包        | 现有内容                                                                            | 不迁移原因与处置                                                                               |
| --------- | ----------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| `test`    | 1f/1,219L `src` + 130f/6,279L `build` + 976f/75,608L `tests` + 42f/101 函数 `.d.zx` | 一致性测试矩阵与测试夹具，不进入编译器正式传递依赖闭包；仅需随主线接口收口同步清理失效测试桩。 |
| `skills`  | 面向 zray 应用开发者的 Markdown 文档                                                | 文档包，禁止写入内部自举源码细节。                                                             |
| `website` | Next.js/Vinext 官网及 1 份 RX/ZX 示例                                               | 展示站点，与自举无关。                                                                         |

---

## 二、跨包依赖与全局执行顺序

切忌自底向上“先切叶子再搭桥”，必须先打通**底座安全与语言能力缺口**，再由小包试点验证大步合并范式，随后按**由外向内、先消跳板、后删活体 seed**的顺序推进三大重型包：

```mermaid
flowchart TD
    P0["Phase 0: 止血与底座安全 (core + std + 固定 stage0)"] --> P1["Phase 1: 语言能力补齐 (genz 独占原地栈 + Loop 块体)"]
    P1 --> P2["Phase 2: 小包试点清零 (lint + pkgs)"]
    P2 --> P3["Phase 3: genz 核心降级与唯一性消桥 (显式帧栈)"]
    P3 --> P4["Phase 4: compiler 项目/模块/后端垂直收口"]
    P4 --> P5["Phase 5: cli 胶水大清扫与单进程生成合并"]
    P5 --> P6["Phase 6: 边界审计与三阶段自编译 (dsl + napi + stage1->2->3)"]
```

---

## 三、所有分包计划必须共守的 6 条硬门禁

1. **正向语义归属与多维验收红线（最高优先级，严禁反向撤回）**：`entries.zig` 入口数、`.d.zx` 原生函数数、`@ptrCast`/`anyopaque` 与 `Zig 换手率` 均为辅助指标，**绝对禁止通过删除已有 RX/ZX 编排或逻辑、把控制流或状态退回手写 Zig 来换取上述指标下降**；每批必须同步验证 **RX/ZX 实际接管的业务/编排范围净扩大 + 非平台手写 Zig 净退出 + 正确性/三阶段自编译/性能达标**。
2. **绝对工作量与正向方向评估（`Zig 换手率` 仅作参考，不作硬卡点）**：以生产 Zig 净删除绝对量、物理退役 `.zig` 文件数、有效 RX/ZX 实质净增以及主控对交付工作量充实度与迁移方向的判定为准，不为了压低增删比回避深水区，也不为了凑行数堆砌注水代码或机械拆碎上层调用链。
3. **边界只减不增红线**：在正向吸收底层 Zig 的前提下，`compiler/build/entries.zig`、`cli/build/*.json`、全仓 `.d.zx` `declare function` 及 `@ptrCast`/`anyopaque` 数量每阶段应同步净下降；不得以删 RX/ZX 退回 Zig 伪装“降边界”，亦不得新增纯选项/路径 `.d.zx` getter 或在 ZX 内使用 `mutable_opaque` 副作用回调（纯值直接入参，运行期共享可变对象由 `.store.rx` `<Store>` 显式承载）。
4. **禁止“活体双轨”继续生长**：停止新增 `*_seed.zig` 与 `if (generated)` 分支；阶段收口切换固定 `stage0` 引导器，旧实现直接物理删除。
5. **禁止 UB 换通过**：严禁使用 `*const anyopaque` + `@constCast` 写入宿主内存，严禁以 `noinline` 掩盖 `ReleaseSmall` 优化错误。
6. **1,500–3,000 行大步垂直收口与分层验证**：开发期仅跑受影响包/最小复现；禁止每微批跑全量 17,560 文件对照与三轮交错计时，仅在大阶段收口时集中验收并更新本目录各分包计划与总览。

---

## 四、波次执行记录索引

> 按 [AGENTS.md](../../AGENTS.md) 规范：Wave 1–100 按 **每 5 波一档** 完整留存，Wave 101 起 **每波一档**。

| 波次                                                               | `mutable_opaque` | `opaque` | 业务 `.d.zx` 声明 | RX `host.*` | Store（非 CLI） | `U32Buffer`（`src`） | `void` ZX（授权 setter / 其他） |
| ------------------------------------------------------------------ | ---------------: | -------: | ----------------: | ----------: | --------------: | -------------------: | ------------------------------: |
| Wave 106                                                           |               46 |       82 |             1,009 |         199 |        50（36） |                   25 |                   76（45 / 31） |
| Wave 107                                                           |               46 |       82 |             1,009 |         199 |        50（36） |                   25 |                   76（45 / 31） |
| Wave 108                                                           |               25 |       80 |               832 |         114 |        68（54） |                   25 |                   90（62 / 28） |
| Wave 109                                                           |                8 |       72 |               701 |          43 |        76（62） |                    0 |                   90（70 / 20） |
| Wave 110                                                           |                7 |       67 |               663 |          27 |        76（62） |                    0 |                   90（70 / 20） |
| Wave 111                                                           |                7 |       64 |               622 |          11 |        80（65） |                    0 |                   94（76 / 18） |
| Wave 112                                                           |                5 |       61 |               577 |           6 |        84（68） |                    0 |                   96（86 / 10） |
| Wave 113（已验收）                                                 |                3 |       58 |               535 |           5 |        84（68） |                    0 |                    94（89 / 5） |
| Wave 114（已验收）                                                 |                3 |       56 |               495 |           3 |        86（70） |                    0 |                    93（93 / 0） |
| Wave 115（已验收）                                                 |                3 |       54 |               455 |           3 |        88（71） |                    0 |                    96（96 / 0） |
| Wave 116（已验收）                                                 |                2 |       47 |               427 |           3 |        93（75） |                    0 |                  103（103 / 0） |
| Wave 117（已验收）                                                 |                2 |       43 |               407 |           3 |        98（79） |                    0 |                  108（108 / 0） |
| Wave 118（已验收）                                                 |                2 |       40 |               384 |           3 |        99（80） |                    0 |                  109（109 / 0） |
| Wave 119（已验收）                                                 |                2 |       28 |               319 |           0 |       111（86） |                    0 |                  121（121 / 0） |
| Wave 120（已验收）                                                 |                2 |       10 |               152 |           0 |       118（90） |                    0 |                  127（127 / 0） |
| Wave 121（已验收）                                                 |                2 |        6 |                98 |           0 |       125（97） |                    0 |                  136（136 / 0） |
| Wave 122（已验收）                                                 |                2 |        3 |                85 |           0 |      135（106） |                    0 |                  147（147 / 0） |
| Wave 123（`3586d8a90` · 已验收）                                   |                2 |        1 |                65 |           0 |      143（114） |                    0 |                  154（154 / 0） |
| [Wave 124](waves/wave-124.md)（`9c348d523` · 已验收）              |                2 |        1 |                55 |           0 |      143（113） |                    0 |                  155（155 / 0） |
| [Wave 125](waves/wave-125.md)（`92888b6b6` · 已验收）              |                2 |        1 |                55 |           0 |      144（114） |                    0 |                  157（157 / 0） |
| [Wave 126](waves/wave-126.md)（`860dc7c99` · 已验收）              |                2 |        1 |                55 |           0 |      144（114） |                    0 |                  157（157 / 0） |
| [Wave 127](waves/wave-127.md)（`28a34e488` · 已验收）              |                2 |        1 |                55 |           0 |      142（112） |                    0 |                  155（155 / 0） |
| [Wave 128](waves/wave-128.md)（`4008f14de` · 已验收）              |                2 |        1 |                54 |           0 |      140（110） |                    0 |                  153（153 / 0） |
| [Wave 129](waves/wave-129.md)（`2ec43816e` · 已验收）              |                2 |        1 |                51 |           0 |      139（109） |                    0 |                  152（152 / 0） |
| [Wave 130](waves/wave-130.md)（`fdecdf0e5` · 已验收）              |                2 |        1 |                51 |           0 |      139（109） |                    0 |                  153（153 / 0） |
| [Wave 131](waves/wave-131.md)（`6c5b57aa8` · 已验收）              |                2 |        1 |                51 |           0 |      138（108） |                    0 |                  156（156 / 0） |
| [Wave 132](waves/wave-132.md)（`986b2f705` · 已验收）              |                2 |        1 |                51 |           0 |      138（108） |                    0 |                  156（156 / 0） |
| [Wave 133](waves/wave-133.md)（`a0ed10bc3` · 已验收）              |                2 |        1 |                51 |           0 |      136（106） |                    0 |                  154（154 / 0） |
| [Wave 134](waves/wave-134.md)（`c70af3364` · 已验收）              |                2 |        1 |                51 |           0 |      136（106） |                    0 |                  155（154 / 1） |
| [Wave 135](waves/wave-135.md)（`f2dafa396` · 已验收）              |                2 |        1 |                51 |           0 |      132（102） |                    0 |                  155（154 / 1） |
| [Wave 136](waves/wave-136.md)（`7cb684c9a` · 已验收）              |                2 |        1 |                51 |           0 |      132（102） |                    0 |                  156（155 / 1） |
| [Wave 137](waves/wave-137.md)（`b2e11aa8f` · 已验收 · 里程碑全验） |                2 |        1 |                53 |           0 |      132（104） |                    0 |                  160（159 / 1） |
| [Wave 138](waves/wave-138.md)（`65456624c` · Tier 1 · 已验收）     |                2 |        1 |                60 |           0 |      129（101） |                    0 |                  157（156 / 1） |
| [Wave 139](waves/wave-139.md)（`74052ddc3` · Tier 1 · 已验收）     |                2 |        1 |                61 |           0 |      131（102） |                    0 |                  163（162 / 1） |
| [Wave 140](waves/wave-140.md)（`a0d044e4d` · Tier 1 · 已验收）     |                2 |        1 |                55 |           0 |       129（99） |                    0 |                  162（161 / 1） |
| [Wave 141](waves/wave-141.md)（`ae3d1008d` · Tier 1 · 已验收）     |                2 |        1 |                54 |           0 |      131（102） |                    0 |                  166（165 / 1） |
| [Wave 142](waves/wave-142.md)（Tier 2 · 已验收）                   |                2 |        1 |                53 |           0 |       127（98） |                    0 |                  166（165 / 1） |

固定引导器已刷新为 Wave 142 Stage 2（SHA-256 `0478373f250a87c66e0f1518f05059c932dd99e49e500cf89d87fdda31b4ddef`）。Wave 142 完成 `Stage 2 == Stage 3` 自编译不动点、8 清单三阶段字节对照（`PARITY_EXACT`）、冷 `main` 中位提速（`4.69s` 墙钟 / `16.59s` CPU / `1.52 GB` RSS）以及 11 项回归与 `test-library-publish` 验收，并在不破坏唯一性的前提下将生成标识符与模块文件名哈希从 64 hex 缩短至 16 hex。

### 历史 5 波归档（Waves 1–100）

- [Waves 001–005](waves/wave-001-005.md)
- [Waves 006–010](waves/wave-006-010.md)
- [Waves 011–015](waves/wave-011-015.md)
- [Waves 016–020](waves/wave-016-020.md)
- [Waves 021–025](waves/wave-021-025.md)
- [Waves 026–030](waves/wave-026-030.md)
- [Waves 031–035](waves/wave-031-035.md)
- [Waves 036–040](waves/wave-036-040.md)
- [Waves 041–045](waves/wave-041-045.md)
- [Waves 046–050](waves/wave-046-050.md)
- [Waves 051–055](waves/wave-051-055.md)
- [Waves 056–060](waves/wave-056-060.md)
- [Waves 061–065](waves/wave-061-065.md)
- [Waves 066–070](waves/wave-066-070.md)
- [Waves 071–075](waves/wave-071-075.md)
- [Waves 076–080](waves/wave-076-080.md)
- [Waves 081–085](waves/wave-081-085.md)
- [Waves 086–090](waves/wave-086-090.md)
- [Waves 091–095](waves/wave-091-095.md)
- [Waves 096–100](waves/wave-096-100.md)

### 单波独立归档（Wave 101+）

- [Wave 101](waves/wave-101.md)（`11b7120d4` · 已完成）
- [Wave 102](waves/wave-102.md)（`1df708af1` · 已完成）
- [Wave 103](waves/wave-103.md)（`ebae849a7` · 已完成）
- [Wave 104](waves/wave-104.md)（`03d85d08a` · 已完成）
- [Wave 105](waves/wave-105.md)（`02b0c6d0b` · 已完成）
- [Wave 106](waves/wave-106.md)（`b3af303c4` · 已完成）
- [Wave 107](waves/wave-107.md)（`988c6bf7d` · 已验收 · 冷生成 CPU 配对中位数减少 2.28 秒）
- [Wave 108](waves/wave-108.md)（`14c7acb2a` · 已验收 · 三阶段哈希一致 · 冷生成产物逐文件一致 · 六套验证通过）
- [Wave 109](waves/wave-109.md)（`567c93c3c` · 已验收 · 三阶段哈希一致 · 三轮冷生成逐文件一致 · 六套验证通过）
- [Wave 110](waves/wave-110.md)（`5e60a8b10` · 已验收 · 三阶段哈希一致 · 三轮冷生成逐文件一致 · 六套验证通过 · 第三轮目标）
- [Wave 111](waves/wave-111.md)（`9f8a8c897` · 已验收 · 三阶段哈希一致 · 三轮冷生成逐文件一致 · 六套验证通过）
- [Wave 112](waves/wave-112.md)（已验收）
- [Wave 113](waves/wave-113.md)（`79c84a1d0` · 已验收）
- [Wave 114](waves/wave-114.md)（`afb1e22b0` · 已验收）
- [Wave 115](waves/wave-115.md)（已验收）
- [Wave 116](waves/wave-116.md)（`51e2e20f1` · 已验收）
- [Wave 117](waves/wave-117.md)（`bdb5a61a9` · 已验收）
- [Wave 118](waves/wave-118.md)（`02410a3c6` · 已验收）
- [Wave 119](waves/wave-119.md)（已验收）
- [Wave 120](waves/wave-120.md)（`7331af98f` · 已验收）
- [Wave 121](waves/wave-121.md)（已验收）
- [Wave 122](waves/wave-122.md)（`100f3dda3` · 已验收）
- [Wave 123](waves/wave-123.md)（已验收）
- [Wave 135](waves/wave-135.md)（`f2dafa396` · 已验收）
- [Wave 136](waves/wave-136.md)（`7cb684c9a` · 已验收）
- [Wave 137](waves/wave-137.md)（`b2e11aa8f` · 已验收 · 里程碑全验 · `PROD_ZIG -3,214` / `EFF_RX_ZX +3,092` / 冷 `main` CPU `17.19s`）
- [Wave 138](waves/wave-138.md)（`65456624c` · Tier 1 · 已验收 · `PROD_ZIG -2,932` / `EFF_RX_ZX +2,189` · 两阶段冒烟通过）
- [Wave 139](waves/wave-139.md)（`74052ddc3` · Tier 1 · 已验收 · `PROD_ZIG -2,067` / `DEL_FILES 16` / `EFF_RX_ZX +2,717` · 增量 Stage 1 与四包回归通过）
- [Wave 140](waves/wave-140.md)（`a0d044e4d` · Tier 1 · 已验收 · `PROD_ZIG -1,804` / `DEL_FILES 15` / `EFF_RX_ZX +2,551` · `AUDIT=PASS POW=PASS`）
- [Wave 141](waves/wave-141.md)（`ae3d1008d` · Tier 1 · 已验收 · `PROD_ZIG -1,527` / `DEL_FILES 4` / `EFF_RX_ZX +1,846` · `AUDIT=PASS POW=PASS`）
- [Wave 142](waves/wave-142.md)（Tier 2 · 已验收 · `PROD_ZIG -1,205` / `DEL_FILES 9` / `EFF_RX_ZX +2,217` · `AUDIT=PASS POW=PASS` · `4.69s / 16.59s / 1.52 GB`）
- [Wave 150](waves/wave-150.md)（Tier 2 · 已验收 · `PROD_ZIG -1,023` / `DEL_FILES 5` / `EFF_RX_ZX +968` · `W2a ZxSlice(T)` · `wave150-stage2 == wave150-stage3`）
- [Wave 151](waves/wave-151.md)（Tier 1 · 已验收 · `PROD_ZIG -1,028` / `DEL_FILES 2` / `EFF_RX_ZX +428` · `emit` O(N^2) 根因定位 + `W2a` 双布局清理 + `rx`/`inference` 自举）

- [Wave 152](waves/wave-152.md)（Tier 2 · 已验收 · `PROD_ZIG -1,155` / `DEL_FILES 5` / `EFF_RX_ZX +1,023` · `emit 11.84s -> 4.19s` 2.82x 根治 + `rx`/`zx` 自举 · `wave152-stage2 == wave152-stage3` SHA-256 `0b2afab2...`）
- [Wave 153](waves/wave-153.md)（Tier 1 · 已验收 · `PROD_ZIG -1,099` / `DEL_FILES 5` / `EFF_RX_ZX +1,173` · `W2b Phase 1` `bridge.zig` 扩至 16 参 + `genz`/`rx`/`zx+backends` 正向自举）
- [Wave 154](waves/wave-154.md)（Tier 2 · 已验收 · `PROD_ZIG -1,054` / `DEL_FILES 6` / `EFF_RX_ZX +1,443` · `W2b Phase 2A` `.inlined` + `origin_storage` 裁剪 + Place Projection + `rx`/`zx+backends+library` 自举 · `wave154-stage2 == wave154-stage3` SHA-256 `2f8447da...`）
- [Wave 155](waves/wave-155.md)（Tier 2 · 已验收 · `PROD_ZIG -1,079` / `DEL_FILES 2` / `EFF_RX_ZX +80` · `W2b Phase 2B-1` + `compiler/{rx,inputs,build/resident,library,backends}` 正向自举 · `wave155-stage2 == wave155-stage3` SHA-256 `1dbe82ba...`）
- [Wave 156](waves/wave-156.md)（Tier 2 · 已验收 · `PROD_ZIG -1,059` / `DEL_FILES 2` / `EFF_RX_ZX +363` · `W2b Phase 2B-2a` + `genz/zx` & `compiler/zx/modules` 正向自举 · `wave156-stage2 == wave156-stage3` SHA-256 `6d250b2e...`）
- [Wave 157](waves/wave-157.md)（Tier 1 · 纯诊断波 · 已验收 · `S3-A2` 并发 HTTP Gateway + `S4-C1` `std:http`/`child_process` + `S4-C2` `std:url`/`querystring`/`path`/`zlib`/`crypto` 零碎片升级 + `--diagnosis-gate` 收口 · `AUDIT=PASS`）
- [Wave 158](waves/wave-158.md)（Tier 1 · 纯诊断波 · 已验收 · `S3-A1` `<Store>` 3 纪元无锁快照/双缓冲压缩（Stage 3 `[x]`、解锁 Stage 4B）+ `S4-C3` 纯值新模块 + `S4-D2` `pkgs` 菱形合一与线性化 · `AUDIT=PASS`）
- [Wave 159](waves/wave-159.md)（Tier 1 · 纯诊断波 · 已验收 · `S4-B2` Chase-Lev 工作窃取与 `<Parallel>` 并发 I/O/只读 Store 放行 + `S4-D1` 增量 LRU/`kqueue` Watch/单次 `fmt+lint` + `S4-D3` 测试二进制合流与 `batch_node_runner` + `test-frontend` 6,693/6,693 零泄漏修复 · `AUDIT=PASS`）
- [Wave 160](waves/wave-160.md)（Tier 1 · 纯诊断波 · 已验收 · `S1-A3` `ExternalTable` 共享冷侧表全仓拆分 + `S1-B1` `StringInterner` 零拷贝评估定案与单测补齐，**Stage 1 全量 `[x]` 完结** · `AUDIT=PASS`）
- [Wave 161](waves/wave-161.md)（Tier 2 · 纯诊断里程碑波 · 已验收 · `Stage 2B Phase 2B-2b + 2B-3` `CanonicalStruct` 单一值优先 ABI 原子统一切换、`.d.zx` 原生签名与 `abi.native`/`abi.layouts` 合一、`wave161-stage2 == wave161-stage3` 12,342 文件零差异、固定引导器刷新 · `AUDIT=PASS`）
- [Wave 162](waves/wave-162.md)（Tier 2 · 纯诊断波 · 已验收 · Phase 2B-3 兼容层退役（`abi.zig`/`ptrOrVal`/`stage0` 桥全清）、`S2-C2` 错误集与 SIMD 扩展、分组 `TaggedUnion` facade + `library.zig`/`facts.collect`/`BasisBuild` 止血（RSS `5.51 GB -> 2.78 GB` -50%、CPU `92.4s -> 60.1s` -35%、Wall `22.11s -> 17.91s`）、`smoke_stage1.py` RSS/墙钟硬门禁落地、`wave162-stage2 == wave162-stage3` 12,360 文件零差异；Stage 2B 保留 P0 内部 `*const` ABI 调整待下波压回 `~600 MB ps / < 10s` · `AUDIT=PASS`）
- [Wave 163](waves/wave-163.md)（Tier 2 · 纯诊断里程碑波 · 已验收 · **Stage 2B Phase 2B-3 默认红线全面恢复**：三轮冷 `main` `10.37s–10.47s` wall / `803–804 MB` max_rss / `12.35 MB` bin、`main` 生成体积 `153.37 MB -> 60.43 MB`（-60.6%）、`stage2 == stage3`（SHA-256 `c8da5be8...`）+ 5 清单 `8,954` 文件零差异、`verify_tier1.py` 12 步 & `test-type-validation` 全绿、固定引导器刷新至 `stage2b-p0-recovered-stage2` · `AUDIT=PASS`）
- [Wave 164](waves/wave-164.md)（Tier 1 · 纯诊断性能波 · 已验收 · **Phase B2 RSS 与唯一性阶段降耗突破**：`smoke_stage1.py` `max_rss` `805 MB -> 651 MB`（**-154 MB**）、`05c_uniqueness_done` `4,586 ms -> 3,880 ms`（`-706 ms`）/ 峰值 `663 MB -> 532 MB`、`emit` `6,017 ms -> 5,301 ms`（`-716 ms`）、`03_infer_done` `535 MB -> 485 MB`；消解 `order/`+`sites/` `45–129 MB` 准备期 `prepare_scratch` COW 爆炸、实现 `Result.compact()` 与 `SyntaxChunk` 12 模块组释放、跳过未用 `type_ast.text`；`STAGE1_SMOKE=PASS` + `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 165](waves/wave-165.md)（Tier 2 · 纯诊断里程碑波 · 已验收 · **Stage 2B 全量完结与固定引导器刷新**：在严格零 `.zx`/`.rx`->Zig 旁路前提下将冷 `main.json` `max_rss` 稳压至 **`507–515 MB`**（**-136 to -144 MB**，`06_types_done` `+100 MB` 峰值清零）、`wall 8.45s–8.47s`、`emit 4.46–4.50s`、`infer 3.08–3.10s`、`bin 12.39 MB`（热态 `46 ms / 29.3 MB`）；完成 `stage1 == stage2 == stage3`（SHA-256 `4257bc9f...`）与 5 清单 `8,268` 文件零差异、固定引导器刷新至 `stage2b-clean-stage2`，解锁 **`Stage 2C`** `S2-C3` 单趟 DAG 摘要 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 166](waves/wave-166.md)（Tier 1 · 纯诊断性能波 · 已验收 · **`Stage 2C` `S2-C3` 完结**：纯 `.rx`/`.zx` Tarjan SCC + 双向 DAG 分层 `VisitBatch` 10 核并行求解 + 热循环去 COW 与缓存短路 + $O(1)$ Store `write_prefix` + `consumption_test` 兄弟字段回归；冷 `main.json` **`wall 7.33s`**（`ZXC_PROFILE=1` `7.05s`）、`05c_uniqueness_done` **`2,128 ms`**（**-1,095 ms / -34%**）、`emit 3,359–3,390 ms`、`max_rss 531–534 MB` · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 167](waves/wave-167.md)（Tier 1 · 纯诊断优化波 · 已验收 · **`Stage 2C` `S2-C1` 完结**：全 DAG 三色迭代自底向上内联 + Tuple/Object SROA + 立即字面量投影折叠、`loop.next` 独占状态原地字段改写及空块/未用纯引用/恒等别名折叠 + `test-midend-opt` 回归；`stage2` **`bin 11.63 MB`**（**-6.4%**）、`06b_funcs 754 ms`（**-7.9%**）、`stage1` 自举 `emit` `6,054 -> 4,161 ms`（**-31.3%**）、`max_rss 533 MB` · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 168](waves/wave-168.md)（Tier 1 · 纯诊断优化波 · 已验收 · **`Stage 2C` `S2-C2a` 完结**：`core/error_effects` `u64` 位图格推导、`bounds/prove.zx` 支配区间与循环归纳变量 BCE（双路直接+投影下标）、`@branchHint(.cold)` 与 `.ptr[@intCast(...)]` 单边界检查、栈唯一性修复消零 `+93 MB` `05a_facts` 峰值 + `s2c2_bce_effects_test.zig`；`stage2` **`bin 11.44 MB`**（较 `12.43 MB` **-8.0%**）、**`max_rss 533 MB`**、`wall 8.61s`、`05a_facts 354 ms / +0 MB` · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 169](waves/wave-169.md)（Tier 2 · 纯诊断里程碑波 · 已验收 · **`Stage 2C` `S2-C2b` & `Stage 2` 全量 `[x]` 完结与固定引导器刷新**：独占 `.filter` 原地双指针紧缩、同尺寸 `.map`（标量 + SIMD）原地覆写与独占 `.splice` 原地平移 + `s2c2b_inplace_test.zig`；`stage2 == stage3` 逐比特不动点（SHA-256 `9427e23c...`、`11.47 MB`）、5 清单 `8,330` 生成文件零差异、三轮冷 `main.json` **`7.50s–7.60s`** / `530–547 MB`（`ZXC_PROFILE=1` `7.23s / 534 MB`）、固定 `stage0` 刷新至 `stage2c-clean-stage2` · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 170](waves/wave-170.md)（Tier 1 · 纯诊断新特性波 · 已验收 · **`Stage 4A` `S4-A1` 受切片保护的名义递归数据类型**：两阶段名义壳预注册、`O(V+E)` 迭代三色值周期检查（拒收无限值直环、放行切片截断递归 ADT）、逆序引用提取/合并/规范化/互模拟及 `genz/src/analysis/` 全前向闭环 + `s4a1_recursive_types_test.zig` 与 `test-recursive-types`（源码/库执行全绿）；`STAGE1_SMOKE=PASS`（`7.52s / 546 MB / 12.50 MB`）· `AUDIT=PASS` + `REPO_RULES=PASS` · 解锁 `S4-C3 std:json`）
- [Wave 171](waves/wave-171.md)（Tier 1 · 纯诊断新特性波 · 已验收 · **`Stage 4C` `S4-C3 std:json` 与 `Stage 4C` 全面 `[x]` 完结**：RFC 8259 零拷贝 `std:json`（递归 `JsonValue`/`JsonMember`/`parse`/`tryParse`/`stringify`/`stringifyPretty`）、`genz` `state/duplicates.zx` `TaggedUnion` 重访环路修复、`json_test.zig` + `test-standard-json`（资源 + 源码/库端到端全绿）；`STAGE1_SMOKE=PASS`（`7.52s / 535 MB / 12.50 MB`）· `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 172](waves/wave-172.md)（Tier 1 · 纯诊断新特性波 · 已验收 · **`Stage 4A` `S4-A2a` 零拷贝 `array.slice(start, end)` 与 UTF-8 边界校验 `string.slice(startByte, endByte)`**：`core/error_effects` `InvalidUtf8Boundary`/`slice(2)` 无 `OutOfMemory` 掩码、前端与正则 IR 校验、`genz` `collections/slice/*` + `workflow/slice_view.rx` 直降（2 指令 `[0x80, 0xC0)` 续字节检查 + `fromSlice(..., 0)`）、所有权/唯一性 `view borrows arr` 别名边与安全 COW 触发、`s4a2_slice_test.zig` + `test-slice-views`（`failing_allocator` 零分配/UTF-8 边界/COW 全绿）；`STAGE1_SMOKE=PASS`（`7.45s / 561 MB / 12.50 MB`）· `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 173](waves/wave-173.md)（Tier 1 · 纯 `100x` 冷态性能/ABI 波 · 已验收 · **`100x Phase A2` `genz_emit_facade` TaggedUnion 转换 + `execution_genz_facade` 4 大重型变体拆离**：`genz_emit_facade` 移除 4 个无调用死操作并转为 `TaggedUnion`（`Input 5,464 B -> 984 B` **-82.0%**、`Output 568 B -> 88 B` **-84.5%**、`main` 生成函数文件 `3,836 -> 3,711` **-125**）；`value_block_register` 并入 `requests_facade`（`entries.zig -1`）、`LowerParallel`/`ExecuteTransform`/`LowerLoop`/`ExecuteStatementTraversal` 拆入 `execution_genz_heavy_facade`（`entries.zig +1`，总净变 `0`，常规 `execution_genz_facade` `In 5,136 B -> 2,840 B` **-44.7%** / `Out 4,600 B -> 2,864 B` **-37.7%**）；冷态 `smoke_stage1.py` `7.45s -> 7.22s`、`ZXC_PROFILE=1` `7.44s -> 7.21s`、CPU `32.80s -> 31.55s`、指令 `484.35B -> 463.95B`（`-20.4B / -4.2%`）· `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 174](waves/wave-174.md)（Tier 1 · 纯 `100x` 冷态 RSS/耗时波 · 已验收 · **`100x Phase B2` Part 1 前端预取与混合编译内存治理**：BFS 边界并行 `.zx` 预取与去掉 `ModuleResult.Indexed` 每模块 `ArenaAllocator`（`02a_prefetch_done` `+293 MB -> +212 MB`，`note 183 -> 107 MB`）；修复 `SourceLinkPublication` scratch 泄漏与 `FunctionStorage.reserve(owner.*, first + count)` 误传增量 Bug；解耦 `Analyzer` `type_suffix` 借用与 `borrow_body`，令 `mixed/ahead.zig` 复用单线程 `zx_scratch`/`check_scratch`（`03e_compile_done` `+568 MB -> +455 MB`）；冷态 `smoke_stage1.py` `562 MB -> 503–504 MB` (`7.16s`) / `bin 12.50 -> 11.20 MB`，冷 `ZXC_PROFILE=1` **`7.21s -> 6.84s`** / `user 31.55s -> 29.28s` / 指令 `463.95B -> 435.86B`（`-6.0%`） / `max_rss 501 MB` · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 175](waves/wave-175.md)（Tier 1 · 纯 `100x` 冷态 RSS/耗时波 · 已验收 · **`100x Phase B2` Part 2 唯一性批处理、分块渲染与 `order/walk` $O(E^2)$ 消除**：`visits.zig` 512 分块与 64 KB `reuse_scratch`、ping-pong `batch_arenas[2]` 及 `ahead.zig` `batch_workers` 并发屏障；`render.zig` 64 窗分块与 `c_allocator` 接入、`profile.zig` `cur_rss`；`analysis/uniqueness/order/walk/apply_batch.zx` 消除 5 条 `edge_*` $O(E^2)$ COW（`.cap = 0` 清零、`05c1..05c3` 峰值由 `501 MB` 压至 **`415 MB`**）；修复 `ir/validate.zig` `validateTypes` 2 KB 栈溢出恢复 `execution.json` 与全 5 清单通过；冷态 `smoke_stage1.py` `504 MB -> 477 MB` (`8.02s / 11.20 MB`)、冷 `ZXC_PROFILE=1` **`6.70s / 28.86s user / 475 MB max_rss`** · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 176](waves/wave-176.md)（Tier 1 · 纯 `100x` 冷态 RSS/耗时波 · 已验收 · **`100x Phase B2` Part 3 `AbiDefinitions` `state/tuple` `.cap = 0` COW 消除、`TypeTable` 单次扩展与分析 Arena 退页**：`state/tuple.zx` + `state/construct/aggregate.zx` 去掉只读 `values`/`views` 回传（`.cap = 0` 清零，`abi_scratch` 容量 **`373 MB -> 19 MB` -19.6x**、`06a0_abi_defs_done` `cur_rss` **`+469 MB -> +181 MB` -288 MB**、`04..09` 后端峰值止于 `272 MB`）；`flow_compile.zig` + `expression.zig` 消除 `rx` 首新类型 `TypeTable` 双拷贝；`ownership/check.zig` + `merging/commit.zig` 临时 Arena 改用 `page_allocator`；冷态 `smoke_stage1.py` `477 MB -> 461 MB`（`8.05s / 11.20 MB`）、冷 `ZXC_PROFILE=1` **`6.66s / 28.72s user / 441 MB max_rss`**（`462,438,400 B`）· `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 177](waves/wave-177.md)（Tier 1 · 纯 `100x` 冷态 RSS/耗时波 · 已验收 · **`100x Phase B2` Part 4 `03e_compile_done` 紧凑列式表去装箱与 `Analyzer` / `hints` 线性度消除**：`duplicates.zx` 向下 BFS 放行 `<= 7` 字段 `has_list` `Kind.Object`（`Expressions` 7 / `Symbols` 5 保留 `ValueList` 扩容，大表维持装箱避免膨胀）；拆出 `expressions/traversal/dispatch.zx` 并整理 `walk`/`enter`/`calls/enter`/`conditional`/`bindings/value` 消除 `Local` `zx_weaken_*`；`expressions/hints/` 移出可变状态中的只读 `context`/`facts` 变为纯 `Role.observe`（试点 `promote.zx` 分配 **`61 MB / 87 MB -> 23 MB / 25 MB` -3.5x**）；干净 `stage2` 冷 `smoke_stage1.py` **`461 MB -> 356 MB`（`-105 MB`，`7.94s / 11.38 MB`）**、冷 `ZXC_PROFILE=1` **`6.63s / 351.6 MB max_rss`**（`03e_compile_done` **`+441 MB -> +335 MB` -106 MB**，`peak footprint` `-97.4 MB`）、5/5 清单及 Tier 1 矩阵全绿 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 178](waves/wave-178.md)（Tier 1 · 纯 `100x` 冷态 RSS/耗时波 · 已验收 · **`100x Phase B2` Part 5 一次性前端/压缩 Arena 及时释放、Split 源零复制与 `inline/run` 线性化**：`generate_parser.zig` `arena` 于 `01_inputs_done` 前立即释放、`Files.text_arena` + `releaseOneShotFrontend` 于 `03f_compact_done` 清退全部前端库存、最小 `FinalizeStage` 剥离 `.source`/`.digest`、`bundle` 落地后即刻释放 `32 MB` `library_arena`；`parseAnalysisModuleSplit` 零复制借用 `sources[row].source`；`genz/analysis/inline/{run,rebuild}.zx` 消除 `04_prepare_done` `+206 MB` 瞬时峰值；干净 `stage2` 冷 `smoke_stage1.py` **`356 MB -> 291 MB`（`-65 MB`，突破 300 MB 关口，`7.94s / 11.36 MB`）**、冷 `ZXC_PROFILE=1` **`6.92s / 298.75 MB max_rss`**（`peak footprint` `290.8 MB`、`-52.9 MB`，`03e` `+335 -> +283 MB`、`07_write` `+351 -> +298 MB`）、5/5 清单及 9 套定向测试全绿 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 179](waves/wave-179.md)（Tier 1 · 纯 `100x` 冷态耗时/RSS 波 · 已验收 · **`100x Phase B2` Part 6 消除所有权全类型表 `references` 扫描与全链路传递**：Pilot 1 `Mirror.Sections` 提前克隆实测 `+47 MB` 逆增即刻回退；Pilot 2 将 14 处 `type_id` 下标 `references[...]` 替换为按需 `referenceType({ types, id })`、全链路清理 `references: bool[]` 传递（47 文件 `EFF_RX_ZX -92`）并物理删除 `ownership/ir/references.zx`；干净 `stage2` 冷 `smoke_stage1.py` **`7.84s / 291 MB / 11.35 MB`**、冷 `ZXC_PROFILE=1` **`6.58s`（`-0.34s`） / `28.35s user` / `416.84B` 指令（`-15.05B / -3.5%`） / `289.14 MB max_rss`（`-9.61 MB`） / `284.59 MB peak footprint`**、`07_write_done` 不再抬升全局峰值（`+289 MB`）、5/5 清单及 9 套定向测试全绿 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 180](waves/wave-180.md)（Tier 1 · 纯 `100x` 冷态 RSS 波 · 已验收 · **`100x Phase B2` Part 7 语法块生命周期释放与前端/分析 COW 及 `bounds/` 零帧分配消除**：`parse_cache.releaseSyntax` + 滑动窗口并发预取压降 `03e` `max_rss` `+289 -> +209 MB`（**-80 MB**）；重构 `inline/expression/copy` 消零 `04_prepare_done` `+180 MB` 尖峰（`dt 53 -> 36ms`）；扁平化 `state/{duplicates,grown_table,has_list,records,row_storage,small_value_table,queries/build}` 与 `types/layout` 循环 + `prepare_scratch.reset(.free_all)`；彻底清理 `bounds/` `357,512 × 320B = 109 MB`（`248 MB` `arena_cap`）热路径堆分配（删 5 `push_*` 文件、拆标量 `simple_{stmt,expr}.zx`、就地复用 `s.frames`），`05a_facts_done` `max_rss` `+288 -> +209 MB`（**-79 MB**）、`00_start..06_types_done` 全程 `<= 225 MB`；干净 `stage2` 冷 `smoke_stage1.py` **`291 -> 278 MB`**（`7.85s / 11.36 MB`）、冷 `ZXC_PROFILE=1` `6.72s / 277.83 MB max_rss`（`-11.31 MB`）/ `269.77 MB peak footprint`（`-14.82 MB`），露显末段 `06b_funcs_done`（`+247 MB`）与 `07_write_done`（`+277 MB`）留待下波；5/5 清单与 9 套定向测试全绿 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 181](waves/wave-181.md)（Tier 1 · 纯 `100x` 冷态 RSS 波 · 已验收 · **`100x Phase B2` Part 8 末段 `07_write_done` 打印帧风暴与 `06b_funcs_done` 并发峰值消解**：`genz/printer/chunks.zx` + `chunks/{empty_frame,emit_name,expand,push_binding,push_expr}.zx` 热节点零临时 `Frame[]` 分配快路径、`type_shards` `alias_batch_size 64 -> 512` 与 `record.zx` 单块 `push`、`type_shards/{components,scope/*,render/aliases}` 与 `partition/root` 扁平化（删 `alias_value.zx`/`item.zx`），彻底打平 `07_write_done` `124 MB` `tree_scratch` 尖峰（`dt 315 -> 271ms`、`cur +160MB`、`max_rss` 不再高于 `06b`）；`modules.zig` `arena.reset(512->128<<10)`/`batch_size 512->128` 与 `TypeScratch.expr_scratch.reset(256->64<<10)` 压降 `06b_funcs_done` `+247 -> +239 MB`；干净 `stage2` 冷 `smoke_stage1.py` **`278 -> 227 MB`**（**-51 MB / -18.3%**，`8.15s / 11.38 MB`）、冷 `ZXC_PROFILE=1` `6.77s / 239.56 MB max_rss`（**-38.27 MB / -13.8%**）/ `231.13 MB peak footprint`（**-38.64 MB / -14.3%**），5/5 清单与 `compiler`/`cli`/9 套定向测试全绿 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 182](waves/wave-182.md)（Tier 1 · 纯 `100x` 冷态耗时与 RSS 波 · 已验收 · **`100x Phase B2` Part 9 `05c` 死表 `usage.plan` 清除、`sites/classify` 快路径与工作池收紧**：移除不可达 `sites/query.zx` 与 `retain.zx` 中 14 组 `usage.plan` 死数组复制、`role.zx` 独立标量 `slot` 消除 `consumes.zx` 1 KB `Query` 复制（`05c1` `note 54 -> 30 MB`、指令 `-17.3B`）；[sites/classify.zx](packages/genz/src/analysis/uniqueness/sites/classify.zx) 新增空站点/单站点/全观察/一致位快路径（配合 [push_repeated.zx](packages/genz/src/analysis/uniqueness/sites/classify/push_repeated.zx)），并调优 `Ring.max_threads 10 -> 12` 与工作池 arena 保留上限（`512/256 -> 128/64 << 10`）；干净 `stage2` 冷 `smoke_stage1.py` **`7.66s / 230 MB / 11.38 MB`**、冷 `ZXC_PROFILE=1` **`6.55s real`（`-0.22s`） / `27.66s user`（`-1.37s`） / `404.38B` 指令（`-23.74B / -5.5%`） / `231.14 MB max_rss`（`-8.42 MB`） / `223.36 MB footprint`（`-7.77 MB`）**、`05c` `1,853 -> 1,558 ms`（**-15.9%**）、`06b` `max_rss +239 -> +231 MB`、`execution` `emit -386 ms`，5/5 清单与 `compiler`/`cli`/9 套定向测试全绿 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 183](waves/wave-183.md)（Tier 1 · 纯 `100x` 冷态耗时与构图去重波 · 已验收 · **`100x Phase B2` Part 10 单趟 `source_graph` 去重、`03e` 并发扩窗与 `05c` 轮次池复用**：`project.zig` 新增 `select_reachable_rx` + `compactReachableRx()` 并移除 `shared_generation.zig` 冗余首趟构图（`02a` 由 2 次降为 1 次、`02_graph_done` 清零）；`mixed/ahead.zig` 持久化每线程 `zx_scratches`/`check_scratches` 并与 `preview.zx` `workers * 8` 协同削减并行栅栏与 ~3,000 次 `page_allocator` 映射（`03e_compile_done` `1,673–1,739 -> 1,373 ms` **-18–21%**）；`uniqueness/program/{driver,visits}.zig` 持久化 `Round.{work,reuse}_scratch`、`Round.open` 预剪不变体及空被调 settled 快路径；干净 `stage2` 冷 `smoke_stage1.py` **`7.56s / 232 MB / 11.38 MB`**、冷 `ZXC_PROFILE=1` **`6.15s real`**（独立 `main` **`6.08s`**，较 `6.55s` **-0.40s** 创仓内冷跑新低）、`infer 2,752–2,775 ms`、`page reclaims -8.9%` / `sys 2.86->2.61s`、`max_rss 231.6 MB`（`463,608` 缺页），5/5 清单（含 `execution 8.63s`）与 `compiler`/`cli`/10 套定向测试全绿 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 184](waves/wave-184.md)（Tier 1 · 纯 `100x` 冷态耗时与 RSS 波 · 已验收 · **`100x Phase B2` Part 11 `03d` 持久 `Resolve.base_index` 与 `06b` 连续 slab 打包**：为 [resolve/model.zx](packages/compiler/src/rx/analysis/inference/resolve/model.zx) `Session`/`Outcome` 与 [resolve/construct.rx](packages/compiler/src/rx/analysis/inference/resolve/construct.rx) 透传 `base_index`/`refreshed`/`insertion` 并在 [inference/types.zig](packages/compiler/src/rx/analysis/inference/types.zig) `Graph.Resolution.apply` 持久化回写 `construction_index`，彻底消除 `constructing/host_lookup.zx` 每解析节点全表重建哈希（**`03d_solver_done` `721 -> 141 ms` -580 ms / 5.1x**）；[cache.zig](packages/compiler/src/backends/zig/cache.zig) + [modules.zig](packages/compiler/src/backends/zig/modules.zig) 在一次性冷构建下将 3,715 份批源码连续打包至 `slab_arena`（**`06b_funcs_done` `cur_rss +205 -> +188 MB` -17 MB**）；干净 `stage2` 冷 `smoke_stage1.py` **`6.76s / 227 MB / 11.38 MB`**（较 `7.56s / 232 MB` **-0.80s / -5 MB**）、冷 `main` **`5.51s real` / `222.7–224.2 MB max_rss`**、`execution` **`7.16s`**（**-1.47s**）、5/5 清单与 `compiler`/`cli`/10 套定向测试全绿、逐字节零差异 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 185](waves/wave-185.md)（Tier 1 · 纯 `100x` 冷态耗时与缺页优化波 · 已验收 · **`100x Phase B2` Part 12 并行冷源读取、`05c` 扁平预构建与 `03b` 签名复用**：[generate_parser.zig](packages/compiler/build/generate_parser.zig) + [files.zig](packages/compiler/build/resident/files.zig) 为一次性冷读取启用 12 线程并发 I/O 与 Blake3 哈希并经 `extra_arenas` 零拷贝接管（**`01_inputs_done` `348 -> 232 ms`**，中小清单全线提速）；[driver.zig](packages/genz/src/zx/uniqueness/program/driver.zig) `.OpenRounds` 扁平 12 核饱和预构建全部 `Unit.facts` 并在 [visits.zig](packages/genz/src/zx/uniqueness/program/visits.zig) `Reuse.apply` 增加零变更预扫快路径（`05c1 #1` `946 -> 882 ms`）；[project.zig](packages/compiler/src/zx/modules/project.zig) + [source_signature.zig](packages/compiler/src/zx/modules/source_signature.zig) 持久化 `sig_arena` 并跳过空 delta/空导出表二次 facade 调用（`page reclaims -8.9k`、`03b_sigs_done 482 -> 457 ms`）；干净 `stage2` 冷 `smoke_stage1.py` **`6.63s / 229 MB / 11.38 MB`**（较 `6.76s` **-0.13s**）、冷 `main` **`5.35s real`**（创仓内新低）、`execution` **`6.99s`**（突破 7s，较 `7.16s` **-0.17s**）、5/5 清单与 `compiler`/`cli`/10 套定向测试全绿、逐字节零差异 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 186](waves/wave-186.md)（Tier 1 · 纯 `100x` 端到端 `zray -> bin` 目标持久化 + `03e` 索引共享与 `extra_arenas` 池复用 · 已验收 · 将**端到端 `zray -> bin` 全冷总耗时与峰值 RSS**（含 `bin/zxc-bootstrap` 与 `zxc build`）持久化写入 `AGENTS.md`/`todos_diagnosis.md`/`perf_rss_100x_diagnosis.md`/`user_request.log`，测得全冷 `bin/zxc-bootstrap` `102.73s / 3.58 GB`（`compile exe` 独占 `~1m / 3G`）与 10 行 `zxc build` `7.71s / 1.05 GB`；合入 `03e` 共享 `readonly_base_index`（`03e 1,372 -> 1,250–1,263 ms`、指令 `-5.0%`）与 `Files.extra_arenas` 池复用；全冷 `stage2` `user 199.13->189.27s`（`-9.86s`）/ `-729k` 缺页（`main 9->7s`、`execution 11->9s`）、`smoke_stage1.py` **`6.56s / 236 MB / 11.38 MB`**、冷 `main` **`5.18s`**、`execution` **`6.81s`**、5/5 清单与 `compiler`/`cli`/10 套定向测试全绿、零字节差异 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 187](waves/wave-187.md)（Tier 1 · 纯 `100x` 端到端 `zray -> bin` 冷态 RSS 2.4x 突破：`execution` 分区拆出、`cli` 解包止漏与 `partitions=0` 兼容 · 已验收 · 轨道 1 修复 [toolchain.zig](../../packages/cli/src/cli/toolchain.zig) `extractArchive` `xz`/`gzip` 临时 Arena 泄漏，冷 `zxc build calc.zx` 峰值 RSS **`1,132 MB (1.05 GB) -> 669 MB (638 MiB)`**（**-441 MiB / -40.9%**）；轨道 2 将 5 个纯 `execution` 入口（`3,828` 文件 / `40.46 MB`）分区缓存出 `compile exe zxc-bootstrap` 单体（仅 2 个 `requires_io` 入口入 `.io`）并经零 `@ptrCast` `execution_host.zig` 对接 `genz`，同时改写 `checksum.zx` 去 `Blake3State` 恢复 `partitions=0` 兼容；全冷 `bin/zxc-bootstrap` 峰值 RSS **`3.58–3.64 GB -> 1.49 GB`（-2.15 GB / -2.4x）**、`compile exe` **`~1m / 3G -> 17s / 1G`**、总冷墙钟 **`102.73–105.93s -> 87.58s`（-15.15s to -18.35s）**；`smoke_stage1.py` **`6.57s / 357 MB / 11.44 MB`**、`compiler`/`cli`/`test-rx(partitions=0)`/`packages/test` Batch A+B 全绿 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 188](waves/wave-188.md)（Tier 2 · 端到端 `zray -> bin` 冷态双线再突破：流式 `tar` 解包、DFS 均衡分区、根签名收敛与 `pack_sources` UAF 修复 · 已验收 · 刷新固定 `stage0` 为 `w188-stage2` (`11.88 MB`，SHA-256 `b32a1eaf...`) · 轨道 1 [toolchain.zig](../../packages/cli/src/cli/toolchain.zig) 新增非 Windows 流式 `tar -xJf` 解包并保留回退，冷 `zxc build calc.zx` 降至 **`5.63s / 314.7 MiB`（330.0 MB，-3.4x vs W186）**、`zxc` footprint `58.3 MiB`；轨道 2 [owners.zx](../../packages/compiler/src/backends/zig/partition/layout/owners.zx) 等实现 DFS 字节均衡 `N=4` 分区（`main` `9.53–9.98 MB`、`execution` `10.01–10.58 MB`），[library.zig](../../packages/compiler/src/backends/zig/library.zig) 收敛根 `signatures.zig` 至 `21 KB / 2.1 KB`，[modules.zig](../../packages/compiler/src/backends/zig/modules.zig) 修复 `pack_sources` 批内 `step.reuse` UAF；全冷 `bin/zxc-bootstrap` 降至 **`71.23s–71.61s / 1.20 GB`**（较 W186 **-31.1s to -34.7s / -3.0x RSS**）、3 阶段逐字节 Fixpoint `w188-stage2 == w188-stage3`、6/6 清单零字节差异、`smoke_stage1.py` **`5.87s / 233 MB / 11.88 MB`**、`compiler`/`cli`/`packages/test` Batch A+B（`test-standard-json`..`test-types-sharding`）全绿 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 189](waves/wave-189.md)（Tier 1 · 跨分区 `callThread` 状态布局签名解锁 `N=8` / `N=12` 均衡分区 · 已验收 · 在 [unit_meta](../../packages/compiler/src/backends/facade/unit_meta/prepare.zx) + [attach_meta.zx](../../packages/compiler/src/backends/zig/function_files/attach_meta.zx) + [prototype_thread.rx](../../packages/genz/src/analysis/module/workflow/execute/signature/prototype_thread.rx) + [resolve_types.zx](../../packages/genz/src/analysis/functions/body/execute/resolve_types.zx) 补齐 `callThread` 跨分区变体及 `StateLayout` 签名，一举打通 `N=8`（**`58.81s / 1.21 GB`**，`main` `4.78–5.18 MB`/片、`execution` `5.06–5.55 MB`/片，`smoke_stage1` `5.93s / 235 MB / 12.30 MB`）与 `N=12`（**`54.32s / 1.21 GB`**，`partition-objects` `9s` / `execution-partition-objects` `9s`）；明确唯一 `>1 GB` 瓶颈只剩 `compile exe zxc-bootstrap` (`17s / 1.21 GB`)；`compiler` (`p8`/`p4`/`test-rx p0`) 与 `cli` (`build`/`test`) 全绿 · `AUDIT=PASS` + `REPO_RULES=PASS`）
- [Wave 190](waves/wave-190.md)（Tier 1 · 根类型自封闭分片 `abi_00` 与根 `types.zig` 瘦身 `94–96%` · 已验收 · 在 [type_shards](../../packages/compiler/src/backends/zig/output/type_shards/run.rx) 新增 `root_files.zx` / `root_scope.zx` / `render/root_facade.rx` 与 `buckets.zx` `bucket 0` 隔离，将 `main/types.zig`（**`2.9 MB -> 170 KB`**）与 `execution/types.zig`（**`3.6 MB -> 155 KB`**）裁剪至仅含根闭包并由 `abi_00_*.zig`（零 `types_all.zig` 出边）自封闭承载，非根分片互引 `types_all.zig`；全冷 `bin/zxc-bootstrap` 峰值 RSS 全面压破 `1 GiB`：**`N=4` `71.47s / 1,003.4 MiB`**（`-148.3 MB`）、**`N=8` `59.39s / 993.6 MiB`**（`-171.9 MB`）、**`N=12` `53.53s / 997.0 MiB`**（`-163.9 MB`）；`smoke_stage1` `6.56s / 228 MB / 11.88 MB`，`compiler` (`p4`/`p8`/`test-rx p0`)、`cli` (`build`/`test`)、`test-types-sharding` 全绿 · `AUDIT=PASS` + `REPO_RULES=PASS`）
