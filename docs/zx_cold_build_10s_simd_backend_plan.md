# zray 冷构建 < 10s、`packages/simd` 与双层原生后端执行方案

> **目标读者**：`/goal` 主控与编译器性能优化执行者
> **创建日期**：2026-12-13
> **状态**：已定案并登记排期（`CB-1` / `CB-2` 已完成；2026-12-24 全面吸收 Blood 双层后端 6 项优势设计：前置基建 `BT-26..28` 在 `MVS-5` 统一 24B ABI 稳定后即可先于 `CB-3` 推进；终局 `CB-3a..g` 排在全栈完全自举 `FS-5` 之后）
> **决策来源（用户 2026-12-13 & 2026-12-24 增补）**：构建 `packages/simd` 基于 Zig SIMD 模块设计数据结构加速构建；端到端冷构建（`zig -> bin`）目标 `< 10s`；开发阶段优先借力 Zig 自托管后端（`-fno-llvm`）；全面采纳 Blood 双层后端 6 项核心工程实践（共享唯一 `LayoutAbiTable`、预编译只读 `libzxc_std.a` 反向裁剪、分片 `Const/Cold/Hot` 三档分层优化、开发态预留槽位原地增量热补丁与页哈希苹果自签名、结构化 `NativeGap` 回退与三路逐字节对拍、可选进程内按需加载 `libLLVM 18+` 结构化直出 `.o`）；终局双层原生后端 `CB-3a..g` 安排在完全自举（`FS-5`）之后。
> **登记位置**：[todos_self_hosted.md](todos_self_hosted.md)「Blood 借鉴能力吸收专项（`BT-26..29`）」、「性能加速专项（`CB-1`/`CB-2` + `BS-1..6`）」与「终局加速专项（`CB-3a..g`，排在 `FS-5` 之后）」，协同 [zx_build_speed_architecture_plan.md](zx_build_speed_architecture_plan.md) 与 [blood_as_teacher.md](blood_as_teacher.md) §6。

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

### 2.4 Blood 自举双层后端源码级实证与 6 项借鉴映射（2026-12-24 全面采纳）

对本机同级仓库 [anomalyco/blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/README.md)（`v0.0.19`）后端源码做全量盘点后确认：Blood 退役早期 Rust 引导种子后，采用 **100% 自举双层后端架构**（非测试源码共 **301 个文件 / 173,167 行**）——即 `codegen`（17f / `10,655L` 共享布局与 ABI）+ `asm`/`dev*`（61f / `24,393L` 自研 ARM64/x86-64 单趟机器码、Mach-O/ELF 直出与槽位热补丁）+ `llvm`/`emit`/`link`（223f / `128,119L` 直生 LLVM IR、进程内按需 `libLLVM 18+` 与分片调度）。

同时，zray 因具备 **全局无环 DAG、无递归、无运行时闭包环境跳板（`NativeThunk`）、无后端 `defer` 异常栈清理、且已有 `genz -> Zig -> LLVM` 兜底全平台** 的结构性优势，无需在自举完成前背负 12.8 万行全量 LLVM IR 发射器，自研快冷通道代码规模可控制在 Blood 原生后端的 **1/3–1/2**。Blood 后端中经实证最高杠杆的 **6 项工程设计** 按两阶段全量吸纳进本方案：

| 借鉴项                                        | Blood 源码实证原型                                                           | 核心工程机理                                                                                                                                    | 在 zray 中的排期与落点                                                                                           |
| :-------------------------------------------- | :--------------------------------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------- |
| **1. 双后端唯一布局与 ABI 表**                | `compiler/codegen/{layout,abi}.blood`（`10,655L`）                           | 结构体偏移/对齐、SSO/48-bit niche、紧凑联合与传参规则在前置层只算一次，双后端只读消费，杜绝布局漂移。                                           | **`BT-26`**（`MVS-5` 后、`CB-3` 前落地，作为 `CB-3a/b/f` 硬前置输入）                                            |
| **2. 预编译只读 `std` 静态包与反向裁剪**      | `compiler/emit/std_archive.blood`（`1,322L`）                                | 预编 `libblood_std-<digest>.a` + 自校验符号依赖索引 `index.pack`，按可达图反向过滤未用单元并校验流式 BLAKE3。                                   | **`BT-27`**（衔接 `BT-11` `std.zxcir`，消灭用户工程重编 `std` ~3–4s 冷税，`CB-3c` 直接复用链接）                 |
| **3. 编译分片 `Const / Cold / Hot` 三档分层** | `compiler/emit/libllvm.blood`（`LIBLLVM_RECIPE` v22 & `LIBLLVM_LEVEL_COLD`） | `ConstShard` `-O0`；`ColdShard` 物理隔离走极简 5 步 `always-inline+sroa+early-cse+simplifycfg+dce`（禁循环展开）；仅 `HotShard` 开满 `-O3`。    | **`BT-28`**（先接入现有 Zig/LLVM 分区构建削减发布耗时，后复用于 `CB-3f` 7 档 `TargetMachine`）                   |
| **4. 预留槽位增量热补丁 + 137L 苹果页签名**   | `compiler/dev_arm64/{macho,incremental,codesig}.blood`                       | 预留 `.text` 扩容区与间接分发表；未写全零 4KB 页直填 `ZERO_PAGE_SHA256` 免算哈希，改单函数仅覆写槽位并重签脏页原子替换，免调 `ld`。             | **`CB-3d` / `BT-29`**（`FS-5` 后纯 RX/ZX 实现，把 `--dev`/`--watch` 单函数热重编压入 **`< 20 ms`**）             |
| **5. `NativeGap` 显式回退 + 三路逐字节对拍**  | `compiler/asm/{native,lower_arm64}.blood` & `dev_arm64/verify_tests.blood`   | 冷门指令显式报结构化 `NativeGap`（开发态平滑回退 LLVM，CI 严格态禁回退）；同批测试跑 `LLVM / 原生冷编 / 原生热补丁` 三路逐字节对拍。            | **`CB-3e` / `BT-29`**（升级原双通道对拍为三路无缓存差分 Oracle，守住零静默错编底线）                             |
| **6. 进程内按需动态加载 `libLLVM 18+`**       | `compiler/emit/libllvm.blood`（`~900L`）                                     | 编译器本体不静态链 LLVM；编译期按需 `dlopen` 宿主 `libLLVM`，每线程 `1 GiB` 预算内独立 `LLVMContext` 内存直吐 `.o`（零子进程、零 `.ll` 落盘）。 | **`CB-3f` / `BT-29`**（后置于 `CB-3a..e` 跑稳之后，严守用户产物 100% 静态链接与全链路结构化 LLVM IR 禁模板红线） |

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
    Now["历史基线 (W386): bootstrap 全冷 110.57s (N=4) / main 8.16s / calc 4.04s"]
    CB1["CB-1 [已完成]:<br/>zig->bin 并行均衡 + Apple ld + 开发态 x86_64 -fno-llvm"]
    CB2["CB-2 [已完成]:<br/>packages/simd (SimdMap/SimdScanner/DenseBitSet/SimdBlake3)"]
    SH["SH-0 .. SH-6 + MVS-0..7 (编译器自举与统一 24B 单一所有者 ABI)"]
    BT26_28["BT-26..28 (MVS-5 后即可落地):<br/>唯一 LayoutAbiTable + 预编译 libzxc_std.a + Const/Cold/Hot 分片分层"]
    FS["FS-1 .. FS-5 (全栈自举 + FS-2 正式 SIMD/系统/FFI 原语)"]
    CB3["CB-3a..g (排在 FS-5 之后 · 终局双层后端):<br/>Fast Native + 槽位增量热补丁/页哈希签名 + 三路 Oracle + 可选进程内 libLLVM"]

    Now --> CB1
    Now --> CB2
    CB1 --> SH
    CB2 --> SH
    SH --> BT26_28
    BT26_28 --> FS
    CB2 -.->|"FS-2 正式语言特性收编"| FS
    FS --> CB3
    BT26_28 -.->|"直接共享布局表、libzxc_std.a 与冷热分层策略"| CB3
```

| 阶段                             | 核心定位                                                         | `zxc-bootstrap` 全冷目标（M6 12 核）                                    | `main.json` 冷生成目标      | 用户 `calc.zx` 冷构建 / 单函数热补丁目标     |
| :------------------------------- | :--------------------------------------------------------------- | :---------------------------------------------------------------------- | :-------------------------- | :------------------------------------------- |
| **历史基线**（W386）             | `N=4` LLVM `-Osmall`                                             | `110.57s` / `1,095.5 MiB`                                               | `8.16s` / `275 MB`          | 全冷 `4.04s` / `310 MiB`                     |
| **`CB-1 + CB-2`（已完成）**      | 分区均衡 + Apple `ld` + `packages/simd` 热表与扫描加速           | `ReleaseSmall` `~83–95s`（`N=4..8`）                                    | `~9.87s`（代码库扩容后）    | `copy_bytes.rx` 全冷 `~3.99s`                |
| **`BT-26..28` 完成后**           | 唯一 `LayoutAbiTable` + 预编译 `libzxc_std.a` + `Const/Cold/Hot` | **Release 构建后端耗时再降 `25%–40%`**                                  | 双后端零重算布局            | **暖工具链全冷 `< 0.5s`**（免重编 `std`）    |
| **`CB-3a..g` 终局（`FS-5` 后）** | 快通道直出 + 槽位热补丁/页签名 + 可选进程内 `libLLVM 18+`        | **Fast Native 全冷 `3–6s`** / `< 400 MiB`<br>（`libLLVM` 发布免子进程） | **`< 2.5s`**（直出结构 IR） | **全冷 `< 150 ms` · 单函数热补丁 `< 20 ms`** |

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

#### 5.2.3 阶段二扩展：Blood 后端前置三项基建（`BT-26..28`，`MVS-5` 统一 24B ABI 稳定后先于 `CB-3` 落地）

在启动全栈终局 `CB-3` 之前，先将不依赖自研机器码发射器、且能立即为现有 `Zig/LLVM` 构建提速并为 `CB-3` 铺平底座的 3 项 Blood 后端基建落地：

1. **`BT-26`：双后端共享唯一 `LayoutAbiTable`（`TypeLayout` + `FnAbi` 单一事实源；前置：`MVS-5` + `BT-15`）**
    - **目标目录**：`packages/core/src/type_table/`、`packages/genz/src/analysis/types/layout/`、`packages/genz/src/analysis/functions/`。
    - **核心设计**：借鉴 Blood `compiler/codegen/{layout,abi}.blood`，把类型内存布局与函数调用约定从 `genz` Zig 语法打印层彻底剥离为独立只读表 `LayoutAbiTable`：
        - `TypeLayout`：确定性记录每个具体类型的 `byte_size`、`abi_align`、自然对齐重排后的字段字节偏移 `field_offsets[]`、24B SSO / 48-bit Slice `niche_kind`、以及紧凑枚举/标签联合的 `tag_width`/`tag_offset`/`payload_offset`；
        - `FnAbi`：确定性记录每个函数形参与返回值的传递类别（`<= 16 B` 纯标量/小聚合走 `DirectReg`、大只读结构走 `ConstPtrBorrow`、`mut` 形参走 `MutPtrInPlace`、大返回值走 `SretOutPtr`）以及纯计算调用链的 `needs_allocator: bool` 裁剪标记。
    - **防漂移硬校验**：在 `Debug` / 单测构建中为跨边界与代表性聚合类型自动发射 Zig `comptime` `@sizeOf`/`@alignOf`/`@offsetOf` 静态断言，确保 `LayoutAbiTable` 计算值与 Zig/LLVM 物理布局 100% 逐字节吻合；未来 `CB-3` 原生快通道与 `libLLVM` 通道**只读查表填偏移，严禁在指令发射层二次计算布局**。

2. **`BT-27`：预编译只读标准库静态包 `libzxc_std-<target>-<digest>.a` 与反向 BFS 调用图裁剪（前置：`BT-11` `[x]` + `MVS-5` + `BT-26`）**
    - **目标目录**：`packages/compiler/src/backends/zig/library/`、`packages/compiler/src/library/`、`packages/cli/src/cli/build/`、`packages/cli/build/`。
    - **核心设计**：在 `BT-11` 已用 `std.zxcir` 省去前端标准库重解析的基础上，进一步对标 Blood `compiler/emit/std_archive.blood` 消灭下游每次 `zxc build` 重编 `std` 机器码的 ~3–4s 开销：
        - **构建期封存**：按 `(target_triple, optimize_tier, layout_abi_digest, std_source_blake3)` 将 `packages/std` 确定性分桶编译并归档为 `libzxc_std-<target>-<digest>.a` 及自签名二进制索引 `index.zxcpack`（记录每个归档成员 `.o` 导出的 `raw_syms[]` 与跨桶传递依赖 `deps[]`）；
        - **消费期反向 BFS 裁剪与防篡改校验**：用户工程执行 `zxc build` 时，通过固定目录描述符链（`O_NOFOLLOW`）与流式 `SimdBlake3` 校验本地只读缓存完整性（生成代数/摘要失配立即拒绝并重生成），按用户可达调用图反向过滤掉已被 `libzxc_std` 覆盖的全部标准库单元（不再为其生成 `.zig` 或重复编译 `.o`），仅将用户业务 `.o` 与 `libzxc_std-<target>-<digest>.a` 送入系统链接器（未来 `CB-3c` 快通道同样直接静态链接该 `.a`）；
        - **逃生与特殊构建豁免**：提供 `--no-std-archive` 显式回退源码全量重编；开启 Sanitizer / 覆盖率插桩或修改本地 `packages/std` 源码时自动旁路预编译归档。

3. **`BT-28`：编译分片 `Const / Cold / Hot` 三档优化分层与冷桶物理隔离（前置：`CB-1a` `[x]`，可独立于 `CB-3` 推进）**
    - **目标目录**：`packages/genz/src/analysis/partition/`、`packages/compiler/src/backends/zig/output/`、`packages/cli/src/cli/build/`。
    - **核心设计**：借鉴 Blood `compiler/emit/libllvm.blood`（`LIBLLVM_RECIPE` v22 & `LIBLLVM_LEVEL_COLD`）与分片规划器，消除“几千行只跑一次的 CLI/报错格式化冷代码陪跑 LLVM `-O3` 循环展开”的编译算力浪费：
        - **基于结构化 IR 事实的确定性三档分类**（严禁靠扫描生成源码文本反推）：
            1. `ConstShard`：仅含顶层静态常量数组/查表（`*.const.zx`）与类型胶水、无可执行函数体的分片 → 编译优化档位设为 **`-O0` / `Debug`**；
            2. `ColdShard`：无循环回边、无 `Vec<T, N>` SIMD 运算、且位于启动入口、CLI 参数/帮助渲染（`std:cli`）、错误格式化或显式冷诊断分支锥内的函数（穿透私有冷辅助函数标识，防止单个私有辅助把冷分片拖回 `-O3`） → **与热分片物理隔离装箱**，走轻量冷优化档（关闭自动循环展开与 SLP 向量化，仅保留基础内联、SROA、CSE 与死代码消除）；
            3. `HotShard`：含循环回边、SIMD 向量算子或被热路径高频调用的核心模块 → 集中装箱并保持完整 `ReleaseFast` / `ReleaseSmall` 深度向量化与内联优化。
        - **验收红线**：全冷发布构建后端总 CPU 耗时显著下降（目标缩减 `25%–40%`），且 `Blood as teacher` 41+5 基准套件运行耗时零回退（`<= +1%`）。

---

### 5.3 阶段三：`CB-3a..g` — 双层原生后端、槽位增量热补丁与可选进程内 `libLLVM`（严格排在 `FS-5` 之后）

> **前置硬约束**：必须等待编译器自举（`SH-6`）、`BT-26..28` 与全栈自举（`FS-1..FS-5`，含 `FS-2` 系统级内存/原子/SIMD 与 C-ABI 正式语言特性）全部完成后启动；`CB-3` 全部代码以 **RX/ZX + `FS-2` 原语**编写，绝不退回手写 Zig。

1. **双层（含可选直连 `libLLVM`）总体分工**：
    - **Fast Native Tier（快冷与毫秒级热补丁通道，默认用于冷构建、`--optimize debug`、`--dev`、`--watch`、快速自举验证）**：
        - 直接只读消费 `core` 紧凑拓扑 IR 与 `BT-26` `LayoutAbiTable`（无指针树、已过借用与所有权降级、全局无环）；
        - **跳过 `.zig` 文本打印、跳过拉起外部 `zig` 进程、跳过 LLVM、免除用户机器 1.37s APFS 解包与 1.15s AMFI 扫签**；
        - 冷态 12 核按函数粒度无锁并发生成机器码，直链 `BT-27` 预编译 `libzxc_std-<target>-<digest>.a`；开发热迭代态直接在预留槽位可执行映像上做函数级原地二进制热补丁与 4 KiB 脏页增量重签（`< 20 ms`）。
    - **Release Optimizing Tier（发布与异构优化通道，用于 `--optimize small/fast`、WASM、FPGA、长尾平台）**：
        - 基础保底通道继续保留成熟的 `genz -> Zig -> LLVM`（享受 `BT-28` 冷热分片分层加速与 100% 跨平台交叉编译能力）；
        - 在 `CB-3a..e` 跑稳后，通过 `CB-3f` 增加**可选进程内按需动态加载 `libLLVM 18+` 直出 `.o` 通道**，为装有 `libLLVM` 的开发/CI 主机彻底消去 `.zig` 落盘与外部编译器子进程开销。

2. **7 步实施路线（`CB-3a`–`CB-3g`）**：
    - **`CB-3a`（Copy-and-Patch 最小可行试点，OOPSLA 2021）**：
        - 在编译器构建期用 LLVM 预编 AArch64（及 x86-64）核心操作码 Stencil 库，严格只读消费 `BT-26` `LayoutAbiTable`；
        - 在极简原型中跑通 `calc.zx` 与 100 个纯计算/控制流测试，验证端到端冷编译 **`< 50 ms`** 且输出语义 100% 一致，实测评估“纯 Copy-and-Patch”与“TPDE 单趟 SSA”在代码密度和实现复杂度上的权衡。
    - **`CB-3b`（TPDE 风格单趟 SSA 原生后端核心，CGO 2026）**：
        - 在 `packages/compiler/src/backends/native/` 实现 1 趟紧凑活跃区间扫描 + 1 趟融合指令选择 / 贪心寄存器分配 / 机器码编码（覆盖 `aarch64` 与 `x86_64`，窄整数算术按 `lower_arm64.blood` 统一在写回点做一次位宽规范化 `and`/`sxt`）；
        - 严禁在机器码发射器内重算结构体/联合偏移，一律查 `BT-26` `LayoutAbiTable`；12 核无锁并发将每个函数发射至独立缓冲区，字符串与只读小字面量支持位置无关就近池化免重定位。
    - **`CB-3c`（自包含 Mach-O / ELF `.o` 发射、`libzxc_std.a` 直链与并行链接）**：
        - 对标 `compiler/asm/{obj_macho64,obj_elf64}.blood`，实现带 24 位符号数与 32 位段偏移前置溢出守卫的极简 Mach-O 64（`MH_OBJECT`）与 ELF 64 目标文件写出器（Mach-O 原地折叠字段 addend）；
        - 直接静态链接 `BT-27` 预编译 `libzxc_std-<target>-<digest>.a`，接入 Apple `ld`（macOS）与 `mold` / `lld`（Linux），严守最终用户产物 **Zero Runtime & 100% 静态链接**。
    - **`CB-3d`（开发态预留槽位可执行映像原地增量热补丁 + 137 行级零页哈希苹果自签名）**：
        - 借鉴 `compiler/dev_arm64/{macho,incremental,codesig}.blood` 与 `compiler/dev_x64/{elf,relocate,dyn_publish}.blood`，为 `--dev` / `--watch` 模式提供免外部 `ld` 的可执行映像（macOS arm64 `16 KiB` 页对齐 `MH_EXECUTE`、Linux `ELF64`）直出与事务化增量补丁引擎（`patch_objects`）：
            1. **固定分发表与尾部代码预留区**：在 `GOT`/`DATA`/`LINKEDIT` 之前预留可增长 `.text` 尾部空间（`space.tail..got`）与间接函数跳板槽位（`entries`）；修改已有函数或新增函数时仅重编受影响函数——新机器码未超原 `sym.capacity` 则原地覆写（不脏化缩短后的不可达尾字节），超出容量则从 `space.tail` 分配新槽并原子改写 8 字节分发表指针（符号表仅改 `n_value` 不搬移名字池）；当预留区耗尽或外部原生 C 依赖变更时自动回退一次干净冷直出。
            2. **纯 ZX 零页缓存苹果 Ad-hoc 代码签名**：在 `backends/native/macos_codesig/` 以纯 ZX 实现 Apple `CodeDirectory v0x20400`（`CS_LINKER_SIGNED | CS_ADHOC`，每 4 KiB 页 32B SHA-256，大端序 SuperBlob 头）；对证明完全落在未写全零预留区 `[zero.lo, zero.hi)` 内的完整 4 KiB 页直接写入预计算常量 `ZERO_PAGE_SHA256`（免 SHA-256 计算），全冷签脏页 `>= 64` 页（256 KiB）时交由 `BT-24` 持久工作窃取池按 16 页分块并行哈希，增量热补丁时**仅重算被覆写槽位触及的少数 4 KiB 页哈希**并经文件锁 `clone_and_swap` 原子替换，将单函数热重编压进 **`< 20 ms`**。
    - **`CB-3e`（结构化 `NativeGap` 显式能力边界回退 + 三路无缓存逐字节差分 Oracle）**：
        - 对标 `compiler/asm/native.blood` 与 `compiler/dev_arm64/verify_tests.blood`：
            1. **强类型 `NativeGap` 契约**：严禁对未覆盖冷门指令硬凑编码或触发非预期崩溃；一切暂未纳入快通道的边角形状（如特殊跨语言 C-ABI 宽聚合、非常规宽度 SIMD 或超大栈帧）统一返回结构化 `NativeGap`——常规用户开发态自动平滑降级至 LLVM 通道完成构建，而在 CI 回归与基准校验开启 `ZXC_BACKEND_STRICT=1` 时将非白名单 `NativeGap` 视作硬失败，防止快通道覆盖率静默倒退；
            2. **三路无缓存差分对拍（`ZXC_BACKEND_DIFF=1`）**：禁用测试纯度裁决缓存（`BT-9`），对 `packages/test` 套件与随机 IR 语料同时独立跑通 **① LLVM 参考通道、② Fast Native 全冷直出、③ Fast Native 函数编辑增量热补丁** 三条路径，逐字节比对 `stdout`、`stderr`、退出码、trap 信号种类及增量补丁页统计，三路任一字节不一致即阻断。
    - **`CB-3f`（可选进程内按需动态加载 `libLLVM 18+` 结构化内存直出 `.o` 发布通道；后置于 `CB-3a..e` 稳定之后）**：
        - 借鉴 `compiler/emit/libllvm.blood`（~900L）与 `compiler/llvm/AGENTS.md`，为追求更快发布/WASM/算子编译的主机提供免 `.zig` 中间文本、免外部编译器子进程的直连 LLVM 通道，同时**死守两条 zray 架构红线**：
            1. **严守 Zero Runtime 与用户产物静态链接红线**：`zxc` 编译出的所有用户应用与库 100% 静态链接、绝不含任何动态加载层；`zxc` 编译器可执行文件自身亦**不静态链接 `libLLVM`**（保持数 MB 轻量单文件），仅在用户显式开启 `--backend=libllvm`（或发布态探测到宿主机/随附工具链存在 `libLLVM 18+` 共享库）时，由编译器宿主经 `FS-2` 类型化 C-ABI 函数指针按需单次加载（自动识别 LLVM 18–21 `LLVMParseIRInContext` `Consumes` 与 LLVM 22+ `LLVMParseIRInContext2` `CallerFrees` 内存所有权契约）；若宿主机无 `libLLVM`，无缝透明回退 `genz -> Zig -> LLVM`（并支持 `--emit llvm-ir` 独立导出）。
            2. **严守全链路结构化 IR 禁字符串模板红线**：严禁通过字符串拼接、插值或 `RawCode` 生成 LLVM IR 文本，亦严禁回头扫描已输出文本推断循环或运行时符号；必须从 `core` 紧凑拓扑 IR + `BT-26` `LayoutAbiTable` 构造强类型结构化 LLVM IR 表（在构造节点时显式登记循环回边、`align 64`、逃逸属性与所需底层 helper 符号集 `EmitMeta`），再由统一 `llvm_printer` 一次性序列化至内存 `MemBuf`。
            3. **7 档 `LLVMTargetMachine` 线程隔离并发调度**：按每 worker `1 GiB` 内存预算在持久工作池上并发编译分片，每个 worker 线程创建各自独立的 `LLVMContextRef` 与完成后即销毁/归位、绝不跨线程共享的 7 档 `LLVMTargetMachineRef`（`-O0`..`-O3`、直接复用 `BT-28` 的 `LEVEL_COLD` = `always-inline,function(sroa,early-cse,simplifycfg,dce)` @ `CodeGenLevelNone`、`-Os`、`-Oz`；非 `-O3` 档默认关闭自动循环展开与交织），直接经 `LLVMTargetMachineEmitToMemoryBuffer` 在内存产出 `.o` 字节流送交并行链接。
    - **`CB-3g`（终局 `< 10s` 冷构建、`< 150 ms` 用户冷构建与 `< 20 ms` 热补丁验收及 Honest Floor 归档）**：
        - 在严格空缓存下实测端到端全冷自举 **`< 10s`**（目标 **`3–6s`**、峰值 RSS **`< 400 MiB`**），用户程序 `calc.zx` 全冷 **`< 150 ms`**，单函数开发态增量热补丁 **`< 20 ms`**；
        - 跑通双/三后端三阶段自编译等价闭环与全量回归矩阵，更新 Honest Floor 实测账本。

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
        1. **三路无缓存 Golden Oracle 差分化测试（`ZXC_BACKEND_DIFF=1`）+ IR Fuzzing**：`packages/test` 回归套件与随机生成的合法 IR 程序同时走 `LLVM 参考通道`、`Fast Native 全冷通道` 与 `Fast Native 槽位热补丁通道` 三路独立编跑，逐字节比对 `stdout`、`stderr`、退出码、trap 信号与安全检查边界（如 [IR契约.md](../packages/core/IR契约.md#L50-L53) 中最小有符号整数对 `-1` 取余等溢出行为）。
        2. **Copy-and-Patch / 预编 Helper 外包高危语义**：Copy-and-Patch 的核心二进制模板（Stencils）由 LLVM `-O3` 预编译生成，指令正确性直接继承 LLVM；即便切换到 TPDE，后端也只编码约 30–50 条高频基础指令（基本算术、比较跳转、load/store、call/ret），而将有符号 `@divTrunc`/`@rem` 边角、大块拷贝、容器扩容等复杂操作降级为调用预编静态 Helper 函数。
        3. **类型化 `NativeGap` 确定性降级（开发态平滑回退 + CI `ZXC_BACKEND_STRICT=1` 严禁退化）**：遇到尚未覆盖的指令、超大栈帧或特殊 FFI 目标时返回结构化 `NativeGap`，用户开发态平滑回退至 LLVM 通道，CI 严格态直接拦截以防覆盖率静默倒退，确保快冷通道只做“可证明等价的加速”，绝不硬编错代码。
        4. **多后端三阶段自举交叉压测**：分别用 `Zig/LLVM`（及可选 `libLLVM`）编出的 `zxc` 与 `Fast Native` 编出的 `zxc` 编译整座 `zxc` 仓库（1.2 万+真实生产模块），校验各套编译器的产出 IR、生成物与测试结果 100% 一致。
        5. **唯一 `LayoutAbiTable` + IR 不变量校验**：进入机器码发射前，IR 已通过类型与所有权校验（`[ownership-audit] total=0`）并绑定唯一 `BT-26` `LayoutAbiTable`，后端额外检查每个函数的栈帧平衡、寄存器存活区间、Mach-O/ELF 偏移上限与页签名零页边界不变量。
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
4. **排期硬依赖**：`BT-26..28` 在 `MVS-5` 统一 24B 单一所有者 ABI 稳定后即可作为独立构建加速里程碑先于 `CB-3` 落地；`CB-3a..g` 严格在 [todos_self_hosted.md](todos_self_hosted.md) 中 `FS-5` 勾选 `[x]` 后方可启动实施（其中 `CB-3f` 可选进程内 `libLLVM` 排在 `CB-3a..e` 快通道验收稳定之后）。
