# zray 冷构建 < 10s、`packages/simd` 与双层原生后端执行方案

> **目标读者**：`/goal` 主控与编译器性能优化执行者  
> **创建日期**：2026-12-13  
> **状态**：已定案并登记排期（`CB-1` / `CB-2` 现阶段作为独立性能波可随时推进；`CB-3` 排在全栈完全自举 `FS-5` 之后）  
> **决策来源（用户 2026-12-13）**：构建 `packages/simd` 基于 Zig SIMD 模块设计数据结构加速构建；端到端冷构建（`zig -> bin`）目标 `< 10s`；开发阶段优先借力 Zig 自托管后端（`-fno-llvm`）；终极方案 3（双层原生自研后端）安排在完全自举（`FS-5`）之后。  
> **登记位置**：[todos_self_hosted.md](todos_self_hosted.md)「性能加速专项（`CB-1`/`CB-2`）」与「终局加速专项（`CB-3`，排在 `FS-5` 之后）」。

---

## 1. 实测基线、硬件约束与 Amdahl 定律归因

### 1.1 实测硬件与工具链环境

- **主机硬件**：Apple M6（12 核 ARM64 `aarch64-macos`，128-bit NEON 向量单元，24 GiB 统一内存 UMA）。
- **编译器工具链**：Zig `0.17.1`（标准库自带 `std.simd` 与语言内建 `@Vector` / `@reduce`）。

### 1.2 端到端冷构建实测账本

严格依据本仓实测档案（[perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 与 [wave-386.md](自举执行计划/waves/wave-386.md)），区分**全冷构建**各个环节的时间占比：

| 目标链路                                                                      | 实测全冷耗时 / 峰值 RSS                                                                      | `zray -> .zig`（本仓可控）                                         | 下游 `zig -> .o -> bin`（外部工具链）                       | 关键瓶颈归因                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| :---------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------- | :----------------------------------------------------------------- | :---------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **编译器自举 `zxc-bootstrap`**（`-Doptimize=ReleaseSmall`）                   | 默认 `N=4`：**`110.57s` / `1,095.5 MiB`**<br>历史 `N=12`（W192）：**`54.65s` / `952.1 MiB`** | `main` 冒烟 **`8.16s` / `275 MB`**（`4` 清单并行生成总计仅占 ~8%） | **`~95–100s`（`N=4`，占 85%–92%）**<br>**`~45s`（`N=12`）** | 1. [build.zig](../build.zig#L25) 默认 `N=4`，12 核空转 8 核；<br>2. 非分区主干 `compile exe zxc-bootstrap` 单线程 LLVM 独占 **`~16s`**（单项即击穿 10s）；<br>3. `2N` 个独立 `zig build-obj` 进程重复解析 `std` 与 `zxc_abi`；<br>4. [parser.zig](../packages/compiler/build/parser.zig#L317) 将 `-fno-llvm` 锁死在 `x86_64` Debug；<br>5. [compiler/build.zig](../packages/compiler/build.zig#L113-L149) 未复用 Apple `ld`（`0.3s` vs Zig Mach-O 链接器 `3.0s`）。 |
| **用户程序 `calc.zx`**（`zxc build --mode app --optimize small`，2 文件样例） | 全冷：**`4.04s` / `310.0 MiB`**（W193 基线 `4.04–4.31s`）                                    | **`5–18.5 ms` / `13.5 MiB`**（仅占 **0.4%**）                      | **`~4.0s`**（占 **99.5%+**）                                | 1. APFS 解压上游 Zig `20,792` 个文件：**`1.37s`**；<br>2. macOS AMFI 首次扫签 `130 MB` `zig` Mach-O：**`1.15s`**；<br>3. 冷态 `zig build-exe -Osmall`（LLVM 后端）：**`1.39s`**。                                                                                                                                                                                                                                                                                   |

### 1.3 Amdahl 定律硬结论

- **仅构建 `packages/simd` 无法把 `zig -> bin` 压到 `< 10s`**：当前 `zxc` 自身的 `zray -> .zig` 在自举全冷构建中仅占 `~8%`（`~8.2s`）。即使 `packages/simd` 将 `zxc` 前端/中端加速到 `0s`，由上游 `zig` + LLVM 主导的后端编译与链接仍然需要 `45s–100s`（单主干 `exe` 单线程 LLVM 就达 `~16s`）。
- **`packages/simd` 的真实价值**：负责把 `zxc` 自身 `zray -> IR -> .zig`（含 `infer`/`emit`/缓存指纹）从 `~8.2s` 压至 **`~2–3s`**，并提升生成程序与运行时吞吐；而要把 **`zig -> bin` 端到端全冷**压进 `< 10s`，必须同步治理 `zig -> bin` 并行长尾、开发期借力 `-fno-llvm`，并在完全自举之后落地双层原生后端。

### 1.4 为什么否决 GPU 并行编译

结合学术界多篇 GPU 编译论文实证（详见 §2），**通用前端/语义/后端编译不适合搬到 GPU 上追求 `< 10s` 冷构建**：

1. **严重的 SIMT 分支发散（Warp Divergence）与不规则访存**：词法状态转移、递归下降/语法规约、类型合一、指令选择与寄存器分配充满数据依赖分支，GPU 同线程束（Warp）遇到分支发散会退化为串行；
2. **数据规模与派发税不匹配**：`zxc` 全部 `.zx`/`.rx` 源码共约 `15.6 MB`（约 1.2 万个独立小文件/函数），即便 Apple M6 拥有 UMA 统一内存，GPU 内核编译、Command Buffer 派发、栅栏同步与边界和解开销仍显著高于 12 核大核 CPU 直接并行；
3. **上游 LLVM 无法运行在 GPU 上**：占 85%–92% 耗时的 `zig` + LLVM C++ 后端无法迁移至 GPU。
4. **吸收与边界**：我们只吸收 `Co-dfns` 的**扁平无指针数组树表示**（Flat Parent/Depth Vectors）并将其运行在 **12 核 CPU + NEON SIMD** 上；Apple Silicon GPU 算力仅保留给未来适合规则稠密并行的子领域（如大规模 FPGA 布局布线或批量 SMT 求解）。

---

## 2. 学术论文与前沿工程调研结论

### 2.1 SIMD 与数据导向结构（支撑 `CB-2` `packages/simd`）

| 论文 / 工程文献                                                                                                               | 核心思想与数据结构                                                                                                                            | 对本仓 `packages/simd` 的直接落点                                                                                                                        |
| :---------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Gene Myers (JACM 1999)**<br>_A Fast Bit-Vector Algorithm for Approximate String Matching Based on Dynamic Programming_      | 将编辑距离 DP 矩阵相邻差分 $\{-1,0,+1\}$ 编码为位向量，把 $O(mn)$ 转为 $O(\lceil m/w \rceil n)$ 位并行运算（配合 AVX-512 可获得数十倍加速）。 | 解释了位并行 + SIMD 只对**连续内存、无分支内层核**生效的边界；本机 Apple M6 主力向量宽为 128-bit NEON（`std.simd` / `@Vector(16, u8)`）。                |
| **Langdale & Lemire (VLDB 2019)**<br>_Parsing Gigabytes of JSON per Second_ (`simdjson`)                                      | Stage 1 利用 NEON `vqtbl1q_u8` 16B 查表并行分类字符 + 无进位乘法/前缀异或定位引号转义 + `ctz` 结构位图提取，单核达 **2–4 GB/s**。             | 改造 `compiler` 词法与 XML 扫描热路径及 `packages/std` 字节扫描，消除逐字节分支循环（契合 [deepthink_optimization.md](deepthink_optimization.md) P7）。  |
| **Cameron et al. (ASPLOS 2011 / HPCA 2014)**<br>_Parabix: Boosting the Efficiency of Text Processing on Commodity Processors_ | **并行位流（Parallel Bit Streams）**：将字节流转置为 8 条位流，用 SIMD 位运算并行推进 UTF-8 校验、转义与正则匹配（提速 **2x–7x**）。          | 扩展 [fast.zig](../packages/std/src/bytes/fast.zig) 与 [utf8.zig](../packages/core/src/utf8.zig)，覆盖源码转义、字符串打印扫描与格式化空白处理。         |
| **Google Abseil SwissTable (2017)** & **Bender et al. (SIGMOD 2023)** _IcebergHT_                                             | 控制字节数组 `ctrl: []u8` 与键值数据槽分离，单次 `@Vector(16, u8)` 比较同时探测 **16 个槽位的 H2 指纹**，高负载因子下几乎零缓存未命中。       | 重塑 [bytes_index](../packages/core/src/bytes_index/) 字符串驻留池与 [u64_map](../packages/core/src/u64_map/)，加速 `TypeTable` 结构去重与语义缓存查表。 |
| **Lemire, Kaser & Kurz (SPE 2016/2018)**<br>_Consistently faster and smaller compressed bitmaps with Roaring_                 | 分块混合位图（有序数组 / 稠密 8 KB 位图 / RLE 容器），SIMD 加速批量交并差与 `popcount`。                                                      | 加速 `genz` 唯一性、所有权、借用与活跃槽位数据流集合计算（`05a`/`05c`）。                                                                                |
| **Vollmer et al. (PLDI 2019)** _LoCal / Gibbon_ & Zig ZIR / InternPool DoD                                                    | 紧凑连续线性缓冲区 + 扁平标签数组（消除指针追踪与跨页跳跃）。                                                                                 | 与 [deepthink_optimization.md](deepthink_optimization.md) P1（76 列 → 5 数组紧凑 IR）协同，支持 `@Vector(16, u8)` 批量筛选节点类型。                     |
| **Barenghi et al. (SLE 2012/2015)**<br>_PAPAGENO: A Parallel Parser Generator for Operator Precedence Grammars_               | 基于局部可归约算符优先文法的文件内块级并行语法分析。                                                                                          | 证伪文件内重型并行解析在本仓的必要性：本仓有约 1.2 万个小文件，**文件级多核并行 + 文件内 SIMD 扫描**综合收益远高于文件内并行规约。                       |
| **O'Connor et al. (2020)** _BLAKE3_                                                                                           | 基于 Merkle 树的 4 路 NEON / 8 路 AVX2 并行向量化哈希，吞吐达数 GB/s。                                                                        | 加速内容寻址构建缓存、语义摘要指纹与 `.zxc-files` 分区清单哈希。                                                                                         |

### 2.2 GPU / 数据并行编译文献

- **Aaron W. Hsu (PhD 2019, Indiana Univ.)**, _A Data Parallel Compiler Hosted on the GPU_ (`Co-dfns`)：证明用扁平父向量/深度向量替代指针 AST 可实现全数据并行编译，但强依赖 APL 规则配列语义与极大批量负载。
- **Mendez-Lojo, Burtscher & Pingali (OOPSLA 2012)**, _A GPU Implementation of Inclusion-based Points-to Analysis_：GPU 波前传播仅在百万边级稠密迭代不动点图上有优势；`zray` 全局无环 DAG 天然支持单趟拓扑扫。
- **Canny, Hall & Klein (ACL 2013) / Hall et al. (2014)**, _Sparser, Better, Faster GPU Parsing_：实证通用文法在 GPU 上存在严重稀疏浪费与 SIMT 分支发散。

### 2.3 超高速冷编译后端与并行链接（支撑 `CB-1` & `CB-3`）

- **Schwarz, Kamm & Engelke (arXiv:2505.22610, May 2025 / CGO 2026)**, _TPDE: A Fast Adaptable Compiler Back-End Framework_：用 **1 趟轻量分析 + 1 趟融合代码生成**（把指令选择、线性/贪心寄存器分配与编码合并在单趟内）直接适配 SSA IR；`TPDE-LLVM` 编译速度达 LLVM `-O0` 的 **8x–24x**，运行性能与 LLVM `-O0` 持平，代码膨胀仅 10%–30%。**约束核查**：官方 [tpde2/tpde](https://github.com/tpde2/tpde) 目前原生支持 ELF（x86-64 / AArch64），**尚未开箱支持 macOS Mach-O**，但在完全自举后可直接将其算法落地为 `zxc` 原生 AArch64/x86-64 后端并直出 Mach-O/ELF `.o`。
- **Xu & Kjolstad (OOPSLA 2021)**, _Copy-and-Patch Compilation: A fast compilation algorithm for high-level languages and bytecode_：编译编译器时用 LLVM `-O3` 预生成带重定位空洞的二进制模板（Stencils），编译用户代码时直接以 SIMD `memcpy` 拼接并回填立即数/跳转地址，速度比 LLVM `-O0` 快 **100 倍**，运行期比 LLVM `-O0` 还快 **14%**。非常适合作为 `CB-3a` 的最小可行试点。
- **Rui Ueyama (arXiv:2608.23228, 2026 / ASPLOS 2027)**, _mold: A Massively Parallel Linker_：通过将输入 `.o` 解析与全局符号决议彻底解耦，全阶段使用并发哈希表与并行重定位写出，实现相对 `lld` **2.4x–16.1x** 提速。直接启发本仓在 `CB-1b` 接入 Apple `ld` 并在 `CB-3c` 保持极简并行链接。
- **Johnson, Amini & Li (CGO 2017)** _ThinLTO_ & **LLVM 2026 MTPC RFC**：通过均衡拆分子模块与并行后端避免单模块单线程长尾（直接对应本仓 `compile exe zxc-bootstrap` `16s` 单核瓶颈）。

---

## 3. 本机 Zig `0.17.1` 自托管后端（`-fno-llvm`）实测证据与借力边界

本仓已在 [parser.zig](../packages/compiler/build/parser.zig#L317)、[binary.zig](../packages/cli/build/binary.zig#L53-L93) 与 [system_link.zig](../packages/cli/build/system_link.zig) 预留 Zig 自托管后端通路，并在 [设计.md](2026-10-11/增量编译流水线/设计.md#L146-L167) 记录过 `x86_64` Debug 下 64 分区 `11s` / 增量 `3.8s` 的实测效果。

### 3.1 2026-12-13 Apple M6（`aarch64-macos`, Zig `0.17.1`）隔离实测结果

| 最小验证用例                              | 命令与模式                        | 实测结果                                                            | 结论与影响                                                                                                                        |
| :---------------------------------------- | :-------------------------------- | :------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------- |
| 纯标量 `export fn` / `std.hash.Wyhash`    | `zig build-obj -ODebug -fno-llvm` | **`rc=0`, `0.048s–0.049s`**（对比 `-fllvm` `0.728s`，**快 ~15x**）  | `aarch64` 标量 `.o` 发射已具备极高速度潜力                                                                                        |
| 含 `@Vector(4, u32)` + `@reduce(.Add, v)` | `zig build-obj -ODebug -fno-llvm` | **失败：`error: unimplemented reduce`**                             | 直接阻断 [fast.zig](../packages/std/src/bytes/fast.zig#L15)、[utf8.zig](../packages/core/src/utf8.zig#L10) 与新建 `packages/simd` |
| 最小 `pub fn main() void {}` 可执行文件   | `zig build-exe -ODebug -fno-llvm` | **超时（`> 5s`）且 11s 内 RSS 飙至 `12.47 GB` 被 `OOM_GUARD` 击杀** | Zig `0.17.1` 在 `aarch64-macos` 上自托管入口/Mach-O 发射尚不成熟                                                                  |

### 3.2 借力策略与两大天花板

1. **开发阶段优先借力 Zig `-fno-llvm`**：
    - **`x86_64` 立即可用**：在 [settings.zx](../packages/cli/src/cli/build/command/settings.zx) / [native.zig](../packages/cli/src/cli/build/native.zig) 中为 `x86_64` 原生 `--optimize debug`（配合系统链接器）打开 `-fno-llvm` 选项；
    - **`aarch64-macos` 自动探针跟进**：维护只读探针脚本 `scripts/probe_zig_self_hosted.py`（检查空 `main()`、`@Vector/@reduce`、`std.hash` 3 项），一旦 Zig `0.18+` 或 nightly 修复上述阻断，立即放开 [parser.zig](../packages/compiler/build/parser.zig#L317) 的架构限制；
    - **强制 `comptime` 标量回退**：所有 `packages/simd` 模块及现有 `@Vector`/`@reduce` 代码必须提供 `comptime` 非 LLVM 标量回退（避免以后开启 `-fno-llvm` 时被 `unimplemented reduce` 卡死）。
2. **明确借力的 2 个物理天花板（论证为何仍需终局 `CB-3`）**：
    - **天花板 1（优化态/自举生成器仍走 LLVM）**：Zig 自托管后端只面向未优化 Debug；`ReleaseSmall`/`ReleaseFast` 产物及需要高速运行的 `zxc-bootstrap` 生成器本体仍必须走 LLVM（见 [parser.zig](../packages/compiler/build/parser.zig#L13)）。
    - **天花板 2（用户端冷构建外部税）**：只要 `zxc build` 仍依赖外部 `zig` 发行版，初次构建就绕不开 `1.37s` APFS 解压 `20,792` 文件 + `1.15s` macOS AMFI 首次扫签。因此 **终极 `< 10s`（及用户端 `< 150 ms`）双层原生后端 `CB-3` 必然立项，但严格安排在全栈完全自举 `FS-5` 之后，且全部以纯 RX/ZX 实现**。

---

## 4. 三阶段总体架构与量化目标

```mermaid
flowchart TD
    Now["当前基线: bootstrap 全冷 110.57s (N=4) / main 8.16s / calc 4.04s"]
    CB1["CB-1 (立即可做 · 独立性能波):<br/>zig->bin 并行均衡 + 拆 16s 长尾 + Apple ld + 开发态 -fno-llvm"]
    CB2["CB-2 (立即可做 · 独立性能波):<br/>packages/simd (SwissTable/NEON Scanner/SimdBitSet/SimdBlake3)"]
    SH["SH-0 .. SH-6 (编译器本体自举)"]
    FS["FS-1 .. FS-5 (全栈自举 + FS-2 正式 SIMD/系统原语)"]
    CB3["CB-3 (排在 FS-5 之后 · 终局方案 3):<br/>双层原生后端 (Fast TPDE/Copy-and-Patch + Release Zig/LLVM)"]

    Now --> CB1
    Now --> CB2
    CB1 --> SH
    CB2 --> SH
    SH --> FS
    CB2 -.->|"FS-2 正式语言特性收编"| FS
    FS --> CB3
```

| 阶段                         | 核心定位                                                          | `zxc-bootstrap` 全冷目标（M6 12 核）                                 | `main.json` 冷生成目标      | 用户 `calc.zx` 全冷目标                   |
| :--------------------------- | :---------------------------------------------------------------- | :------------------------------------------------------------------- | :-------------------------- | :---------------------------------------- |
| **当前基线**（W386）         | `N=4` LLVM `-Osmall`                                              | `110.57s` / `1,095.5 MiB`                                            | `8.16s` / `275 MB`          | `4.04s` / `310 MiB`                       |
| **`CB-1` 完成后**            | 核数自适应 + LPT + 拆 `16s` 主干 + Apple `ld` + Debug `-fno-llvm` | **ReleaseSmall `22–32s`**<br>（`x86_64` Debug `-fno-llvm` `10–15s`） | `~7.5–8.0s` / `≤ 275 MB`    | 暖工具链 Debug 显著下降                   |
| **`CB-1 + CB-2` 完成后**     | 加入 `packages/simd` 加速前端/中端/缓存                           | **ReleaseSmall `16–25s`**                                            | **`2.0–3.5s`** / `≤ 250 MB` | 前端 `zray->.zig` `< 10 ms`               |
| **`CB-3` 终局（`FS-5` 后）** | 双层原生后端（快冷通道直出 `.o` + 保留 LLVM 发布通道）            | **Fast Native 全冷 `3–6s`** / `< 400 MiB`                            | **`< 2.5s`**（直出 IR）     | **全冷 `< 150 ms`**（免 Zig 解包与 AMFI） |

---

## 5. 详细执行方案

> **共同执行铁律**：遵循 [WAY.md](../WAY.md) 与根 [AGENTS.md](../AGENTS.md)——**先小范围试点 A/B 实测（Wall / CPU / 峰值 RSS / 产物体积 / 逐字节等价）再扩面**；功能波、删 Zig 自举波与性能波严格分离；若任何试点引发相对基线 `RSS > 1.5x` 或墙钟退化 `> +3s`，立即回退重设计。

### 5.1 阶段一：`CB-1` — `zig -> bin` 并行度/长尾治理与开发态 `-fno-llvm` 借力（立即可做）

#### `CB-1a`：自适应分区数与 LPT 负载均衡

- **目标文件**：[build.zig](../build.zig#L25-L26)、[packages/compiler/src/backends/zig/output/](../packages/compiler/src/backends/zig/output/)、[packages/genz/src/analysis/partition/](../packages/genz/src/analysis/partition/)。
- **改动设计**：
    1. 将 [build.zig](../build.zig#L25) 原生 `ReleaseSafe`/`ReleaseSmall` 默认分区数从硬编码 `4` 改为随主机逻辑核数自适应（例如 `@min(@max(std.Thread.getCpuCount() catch 4, 4), 12)`，继续保留 `-Dgenerated-partitions` 显式覆写）。
    2. 将分区划分从简单哈希均分升级为按“函数体字节/语句规模估算值”降序排布的 **LPT（Longest Processing Time）贪心装箱**，配合目录亲和度约束，消除 `part_0` 明显大于其余分区的长尾不均（见 [perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md#L51) `part_0 29.5 MB` vs `part_3 0.12 MB`）。
- **试点与验收**：对比 `N=4` vs 自适应 `N` + LPT 3 轮全冷 `bootstrap-stage` 与 `tier1`，确认墙钟显著下降且 6 清单 `PARITY_EXACT`。

#### `CB-1b`：`bootstrap-stage` 接入平台系统链接器

- **目标文件**：[packages/compiler/build.zig](../packages/compiler/build.zig#L113-L149)、[packages/cli/build/system_link.zig](../packages/cli/build/system_link.zig)。
- **改动设计**：提取共享的平台链接辅助（macOS 下调用 `xcrun clang` 驱动 Apple `ld` 并传 `-Wl,-stack_size,0x1000000`），让 `zxc-bootstrap` 在本机构建时避开 Zig 0.17 内置 Mach-O 链接器（实测 `~0.3s` 替代 `~3.0s`）。
- **试点与验收**：验证产出 `zxc-bootstrap` 在三阶段自编译下 `stage1 == stage2 == stage3`（或稳定链接属性与 6 清单生成物逐字节一致）及全部回归测试通过。

#### `CB-1c`：拆分 `zxc-bootstrap` 主干 `16s` 单线程 LLVM 长尾

- **目标文件**：[packages/compiler/build.zig](../packages/compiler/build.zig)、[packages/compiler/build/parser.zig](../packages/compiler/build/parser.zig)。
- **改动设计**：
    1. 实测定位 `compile exe zxc-bootstrap` 内哪几组模块拖长了单线程 LLVM 优化期（如非分区 `io`、`host` 与手写 `compiler`/`genz`/`rx` 根模块）。
    2. 将大块可独立编译的宿主/生成模块拆分为独立静态库或并行 `.o` 编译步（`addObject` / `addLibrary`），使多核同时消化；同步结合 [deepthink_optimization.md](deepthink_optimization.md) P5 收窄每分区 `abi` 导入膨胀，降低单分区编译内存与时长。
- **试点与验收**：测量单步 `compile exe zxc-bootstrap` 墙钟与整体峰值 RSS，确保总冷构建耗时下降且峰值 RSS 不超过基线上限。

#### `CB-1d`：开发态 Zig `-fno-llvm` 借力与 `aarch64` 自动探针

- **目标文件**：[packages/cli/src/cli/build/command/const.zx](../packages/cli/src/cli/build/command/const.zx)、[settings.zx](../packages/cli/src/cli/build/command/settings.zx)、[native.zig](../packages/cli/src/cli/build/native.zig)、新增 `scripts/probe_zig_self_hosted.py`、[parser.zig](../packages/compiler/build/parser.zig#L317)。
- **改动设计**：
    1. 在 CLI 构建参数生成层为 `x86_64` 原生 `--optimize debug`（未显式禁用且宿主机可用平台链接器时）开放 `-fno-llvm` 快速开关，提供 `--backend=llvm|self-hosted` 显式回退控制；
    2. 编写只读探针 `scripts/probe_zig_self_hosted.py`（通过 `scripts/run_bounded.py` 加 15s 超时与 2 GiB RSS 上限），自动检测当前 `zig` 对本机目标的 3 项最小用例：空 `main()` `build-exe`、`@Vector/@reduce` `build-obj`、`std.hash` `build-obj`。只有 3 项全绿时才允许放开 `aarch64` 的 `-fno-llvm` 开关。

---

### 5.2 阶段二：`CB-2` — `packages/simd` 向量化数据结构包（立即可做）

#### 5.2.1 包目录设计与架构红线

```text
packages/simd/
├── build.zig
├── build.zig.zon
├── README.md
├── src/
│   ├── root.zig        # 统一导出 + comptime 架构能力探测 (NEON/AVX2/标量回退)
│   ├── config.zig      # 向量宽度、对齐常数与 hasWorkingVectorReduce() 守卫
│   ├── hash_map.zig    # SimdMap: SwissTable 控制字节 16-way @Vector(16, u8) 探测
│   ├── scanner.zig     # SimdScanner: 16B LUT 字符分类、空白/注释/引号位图扫描
│   ├── bitset.zig      # SimdBitSet: 向量化稠密位集 + 分块 Roaring 混合容器
│   └── blake3.zig      # SimdBlake3: 4-way NEON / 8-way AVX2 并行树哈希
└── tests/
    ├── hash_map_test.zig
    ├── scanner_test.zig
    ├── bitset_test.zig
    └── blake3_test.zig
```

- **红线约束**：
    1. **零运行时 & 零隐藏全局状态**：全部结构通过显式 `Allocator` 或调用方提供缓冲区工作，严格对齐 Zero-copy 契约；
    2. **不污染面向用户的 `packages/std`**：`packages/simd` 为内部基础包，严禁在 `packages/std` 暴露 `mutable_opaque` 或底层原子/裸内存操作；
    3. **`comptime` 后端回退**：当目标后端不支持特定向量原语（如 Zig `0.17.1` `aarch64 -fno-llvm` 缺 `@reduce`）时自动切换等价标量实现，确保开发态后端不崩溃；
    4. **面向 `FS-2` 可替代性**：`SimdMap` / `SimdScanner` / `SimdBitSet` / `SimdBlake3` 均按纯值操作与清晰接口设计，待 `FS-2` 语言级安全 SIMD 原语就位后可直接迁入 RX/ZX 消除包内 `.zig`。

#### 5.2.2 5 个递增试点切片

- **`CB-2a`（底座与微基准验收）**：搭建 `packages/simd` 与 4 大原语单元测试 + 微基准，要求 `SimdMap` 探查吞吐较线性探测提升 `≥ 3x`、`SimdScanner` 吞吐 `≥ 2 GB/s`（M6 实测）且零内存泄漏。
- **`CB-2b`（试点 1 — 字节/词法/XML 扫描）**：接入 [fast.zig](../packages/std/src/bytes/fast.zig)、[find.zig](../packages/std/src/bytes/find.zig)、[utf8.zig](../packages/core/src/utf8.zig) 与 `compiler` 词法/XML 空白跳过与引号定位热路径；实测 `main.json` 前端 `01`/`02a` 阶段耗时及 `test-standard-runtime` / `test-rx-text` 全绿。
- **`CB-2c`（试点 2 — SwissTable 哈希表）**：先试点替换 `BytesIndex`（[bytes_index](../packages/core/src/bytes_index/)）或 `U64Map`（[u64_map](../packages/core/src/u64_map/)）的底层探测内核，覆盖 `TypeTable` 结构去重与语义缓存查找；实测 `main.json` `infer` 耗时与峰值 RSS 均不退化，且 6 清单输出与 `stage0` **逐字节完全一致（`PARITY_EXACT`）**。
- **`CB-2d`（试点 3 — SIMD 位集数据流）**：在 `genz` 唯一性/借用/活跃槽位分析（`05a`/`05c`）中以 `SimdBitSet` 替换最热位的集合并/交/比较循环；实测 `05a`/`05c` 降耗且全仓 6 清单 `[ownership-audit] total=0`。
- **`CB-2e`（试点 4 — `SimdBlake3` 摘要加速）**：将生成缓存指纹与 `.zxc-files` 分区清单哈希接入 `SimdBlake3`（保留摘要兼容开关或统一版本戳），实测 `emit`/`write` 缓存判定加速，并撰写面向 `FS-2` 语言级 SIMD 原语的契约交接表。

---

### 5.3 阶段三：`CB-3` — 双层原生后端：终极 `< 10s` 冷构建（严格排在 `FS-5` 之后）

> **前置硬约束**：必须等待编译器自举（`SH-6`）与全栈自举（`FS-1..FS-5`，含 `FS-2` 系统级内存/原子/SIMD 与 C-ABI 正式语言特性）全部完成后启动；`CB-3` 全部代码以 **RX/ZX + `FS-2` 原语**编写，不走回手写 Zig。

1. **双层架构分工**：
    - **Fast Native Tier（快冷通道，默认用于冷构建、`--optimize debug`、`--watch`、快速自举验证）**：
        - 直接消费经 `packages/simd` 加速产出的 `core` 紧凑拓扑 IR（无指针树、已通过唯一性检查与所有权降级，天然全局无环）；
        - **跳过 `.zig` 文本打印、跳过拉起外部 `zig` 进程、跳过 LLVM、免除用户机器 1.37s APFS 解包与 1.15s AMFI 扫签**；
        - 12 核按函数粒度无锁并发生成机器码，直出 Mach-O / ELF `.o` 后交系统/并行链接器一步成 `bin`。
    - **Release LLVM Tier（发布优化通道，用于 `--optimize small/fast`、WASM、FPGA、形式化验证）**：
        - 保留现有 `genz -> Zig -> LLVM` 通道，保证极致二进制体积与深度向量/循环优化。

2. **5 步实施路线**：
    - **`CB-3a`（Copy-and-Patch 最小可行试点，OOPSLA 2021）**：
        - 在编译器构建期用 LLVM 预编 AArch64（及 x86-64）核心操作码 Stencil 库；
        - 在极简原型中跑通 `calc.zx` 与 100 个纯计算/控制流测试，验证端到端冷编译 **`< 50 ms`** 且输出语义 100% 一致，实测评估“纯 Copy-and-Patch”与“TPDE 单趟 SSA”在代码密度和实现复杂度上的权衡。
    - **`CB-3b`（TPDE 风格单趟 SSA 原生后端核心，CGO 2026）**：
        - 在 `packages/compiler/src/backends/native/` 实现 1 趟紧凑活跃区间扫描 + 1 趟融合指令选择 / 贪心寄存器分配 / 机器码编码（首期覆盖 `aarch64` 与 `x86_64`）；
        - 结合 `zray` 函数天然无环与固定 ABI 契约，以 12 核并行调度每个函数的机器码发射至独立页对齐缓冲区。
    - **`CB-3c`（自包含 Mach-O / ELF `.o` 发射与并行链接）**：
        - 实现极简 Mach-O（`aarch64-macos`）与 ELF（`x86_64-linux` / `aarch64-linux`）目标文件发射器（代码段、只读常量 `.rodata`、极简重定位与导出符号表）；
        - 接入 Apple `ld`（macOS）与 `mold` / `lld`（Linux），并落地与 `packages/std` 底层系统/C-ABI 运行时符号的静态链接契约（Zero Runtime）。
    - **`CB-3d`（双层开关集成与全量差分化等价验证）**：
        - 在 `zxc build` 与自举构建脚本中接入 `--backend fast|llvm`；
        - 对 `packages/test` 全量行为/所有权/并发/`State`/CLI 套件运行 **`fast` vs `llvm` 双通道差分化测试（Differential Testing）**，确保运行结果与错误语义 100% 等价。
    - **`CB-3e`（终局 `< 10s` 冷构建验收与 Honest Floor 归档）**：
        - 在严格空缓存下实测端到端全冷自举 **`< 10s`**（目标 **`3–6s`**、峰值 RSS **`< 400 MiB`**），用户程序 `calc.zx` 全冷 **`< 150 ms`**；
        - 跑通三阶段自编译等价闭环与全量回归矩阵，更新 Honest Floor 实测账本。

3. **架构复杂度边界、稳定性防线与跨平台保障设计**：
    - **（1）与 Zig 自研后端的本质差异（复杂度低 ~10x）**：
      Zig 自研后端必须替代通用系统语言场景下的 LLVM 并自建链接器；而 `CB-3` 直接消费受限且封闭的 [IR契约.md](../packages/core/IR契约.md)，不承担全功能通用后端职责：

        | 对比维度            | Zig 自研后端（通用系统语言）                                                                          | `zray` 快冷后端 `CB-3`（受限专用基线）                                                                  |
        | :------------------ | :---------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------ |
        | **角色定位**        | 覆盖全语言特性、目标替代 LLVM + 自研多平台链接器                                                      | **仅服务开发/快冷通道**；发布优化、WASM、FPGA 与长尾平台全部留给 Zig + LLVM                             |
        | **类型系统**        | 任意位宽整数（`u1`..`u65535`）、`packed` 位偏移指针、任意对齐、`f16`/`f80`/`f128`、任意宽度 `@Vector` | 仅机器原生标量 `u8/u16/u32/u64/i32/i64/f32/f64/bool`（见 [IR契约.md](../packages/core/IR契约.md#L44)）  |
        | **控制流与调用**    | 任意递归、任意 CFG、内联汇编 `asm`、`naked`/`interrupt`/`async`、`va_list`                            | **全局无环 DAG、严格拓扑排序、零递归、零异常栈展开**（错误仅普通整型 tag）                              |
        | **调用约定（ABI）** | 须原生实现 SysV / ARM64 HFA / Win64 等全部 C-ABI 规则                                                 | 内部函数使用**单一极简内部 ABI**（标量走寄存器、聚合走指针）；C-ABI 仅存在于外层 `std` 静态库边界       |
        | **链接器**          | 自研 Mach-O / ELF / COFF / Wasm 链接器与增量补丁                                                      | **不自研链接器**，仅吐最简标准 `.o`（代码段 + 只读常量 + 简单重定位），交给 Apple `ld` / `mold` / `lld` |

    - **（2）稳定性 5 道工程防线**：
        1. **LLVM Golden Oracle 双通道差分化测试 + IR Fuzzing**：`packages/test` 全量回归与随机生成的合法 IR 程序同时走 `Fast Native` 与 `Zig + LLVM` 双通道编跑，逐字节比对 `stdout`、退出码、错误返回与安全检查边界（如 [IR契约.md](../packages/core/IR契约.md#L50-L53) 中最小有符号整数对 `-1` 取余等溢出行为）。
        2. **Copy-and-Patch / 预编 Helper 外包高危语义**：Copy-and-Patch 的核心二进制模板（Stencils）由 LLVM `-O3` 预编译生成，指令正确性直接继承 LLVM；即便切换到 TPDE，后端也只手写约 30–50 条高频基础指令（基本算术、比较跳转、load/store、call/ret），而将有符号 `@divTrunc`/`@rem` 边角、大块拷贝、容器扩容等复杂操作降级为调用预编静态 Helper 函数。
        3. **确定性降级（Graceful Fallback）**：遇到尚未覆盖的指令、超大栈帧或特殊 FFI 目标时，平滑回退至 Zig + LLVM 通道，确保快冷通道只做“可证明等价的加速”，绝不硬编错代码。
        4. **双后端三阶段自举交叉压测**：分别用 `LLVM` 编出的 `zxc` 与 `Fast Native` 编出的 `zxc` 编译整座 `zxc` 仓库（1.2 万+真实生产模块），校验两套编译器的产出 IR、生成源码与测试结果 100% 一致。
        5. **IR/MIR 不变量校验**：进入机器码发射前，IR 已通过类型与所有权校验（`[ownership-audit] total=0`），后端额外检查每个函数的栈帧平衡、寄存器存活区间与对齐不变量。
    - **（3）跨平台分层保障设计（避免 `N ISA × M OS` 组合爆炸）**：
        1. **Tier 1 / Tier 2 分层矩阵**：
            - **Tier 1（主力开发机）**：仅覆盖 `aarch64-macos`、`x86_64-linux`、`aarch64-linux`（后期可选 `x86_64-windows`），只需维护 **2 套 CPU ISA（AArch64 + x86-64）+ 2 种极简 `.o` 头（Mach-O + ELF）**，链接交由原生 `ld` / `mold` / `lld`；
            - **Tier 2（全平台与生产发布）**：其余架构（RISC-V、Windows ARM64、WASM、FPGA）、跨平台交叉编译与所有 `--optimize small/fast` 发布构建透明回落 Zig + LLVM，保持 100% 跨平台能力零折损。
        2. **业务 IR 与 OS 解耦**：全部系统调用、线程与文件网络 API 均收敛在 `packages/std`（Effect Module / 能力边界），业务 IR 100% 平台无关；随发行版附带按目标平台由 Zig/LLVM 预编好的极小 `libzxc_std_<target>.a` 静态库，使快冷通道编业务代码时无需处理任何 OS/头文件差异。
        3. **Copy-and-Patch 交叉移植红利**：若 `CB-3a` 验证纯 Copy-and-Patch 已满足开发态代码质量，同一份 Stencil 源码可直接用 Zig 交叉编译出各平台二进制模板，新增平台只需补齐少量重定位类型（Relocation）回填即可。

---

## 6. 与仓库红线、门禁及排期协同规则

1. **波次严格隔离**：`CB-1` 与 `CB-2` 均须作为**独立性能波**推进，严禁与 `State & Hooks`（`S3`–`S6`）功能实现波或 `SH-*` 自举删 Zig 波混在同一次未提交变更中。
2. **门禁验证命令**：
    - `CB-1` / `CB-2` 每波收口必过：`python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`（`AUDIT=PASS`）、`python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）、`scripts/smoke_stage1.py`（`STAGE1_SMOKE=PASS`）及 `scripts/verify_tier1.py`（`TIER1_VERIFY=PASS`）。
    - 涉及多清单代码生成改动必须复核 6 清单 `PARITY_EXACT`（零差异）与 `[ownership-audit] total=0`。
3. **正向自举不变量**：`packages/simd` 作为底层原生性能基础设施包按白名单演进，**严禁**将 `compiler`/`genz`/`cli` 现有 `.zx`/`.rx` 业务逻辑退回手写 `.zig`；待 `FS-2` 语言级 SIMD 原语成熟后，再将 `packages/simd` 核心逻辑统一迁入 RX/ZX。
4. **排期硬依赖**：`CB-3` 严格在 [todos_self_hosted.md](todos_self_hosted.md) 中 `FS-5` 勾选 `[x]` 后方可启动实施。
