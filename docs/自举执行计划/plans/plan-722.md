# Plan 722 — `GS-2`: `packages/std` Internal Submodule Simplification & `packages/core` Polymorphic Helpers + `Seq<T>` Barrel Streaming

> **对应清单条目**：[todos_self_hosted.md](../../todos_self_hosted.md) `GS-2`（前置 `GS-1` `[x]` `2be4411cf` 已提交并推送 `origin/master`）
> **严格边界**：100% 保持 `std:*` 对外公开签名、`.zxcir` 契约与平台无关红线；零改动官网 `packages/website/`；与删 Zig 自举迁移波严格分离（`PROD_ZIG == 0`）；严守 [zx_codebase_generic_simplification_plan.md](../../zx_codebase_generic_simplification_plan.md) §3“三不改”禁区（保留 `column_view/{u16,u32,u64}.zx` 等不同位宽原语独立）；并发轨道 `--owns` 100% 严格互斥，所有 worker 使用 `Model="Gemini Helium (XHigh)"` + `Workspace="inherit"`，禁止在 worker 内运行任何 `zig build` / `zxc build` / `zxc-bootstrap`。

---

## 并发轨道与严格互斥 `--owns` 划分

### Track A1 — `packages/std/src/{bytes,encoding_std,float,float_std,http_std,integer,json,math}/` 内部子模块拆包壳清理（56 模块 + 7 同域调用点）

- **`--owns`**：`packages/std/src/{bytes,encoding_std,float,float_std,http_std,integer,json,math}/`
- **待办任务**：
    - [x] 在保持 `std:*` 对外公开签名与 `modules.json` 独立 `root` 边界 100% 兼容的前提下，将归属域内全部 **56 个** `0..3` 参元组 `export type Input = [...]` 与零参 `export type Input = void` 子模块简化为具名直接参数 `export default function`（跳过 4 参 `bytes/all_equal.zx`；同步清除 `bytes/*`、`encoding_std/slice_bytes.zx`、`float/*`、`float_std/*`、`integer/*`、`math/*` 中旧式 `in[0]`/`in[1]`/`in[2]` 下标取参及 7 处同目录元组调用；保留 `SmallNeedles`/`ByteSetCtx`、`CandidateSpan`、`WhitespaceVecs`、`Wide128`/`Prepared`/`WideCursor` 等非 `Input`/`Output` 导出类型）

### Track A2 — `packages/std/src/{compress,os_std,process_std,random,regex,secure_map,string,test_doubles,time_std,url}/` 拆包壳与假函数常量清理（60+ 模块）

- **`--owns`**：`packages/std/src/{compress,os_std,process_std,random,regex,secure_map,string,test_doubles,time_std,url}/`
- **待办任务**：
    - [x] 将归属域内全部 **51 个** `0..3` 参元组与零参 `Input = void` 子模块简化为具名直接参数 `export default function`（同步清除 `string/*` 旧式 `in[0]`/`in[1]`/`in[2]` 下标取参；保留 `string/find_bytes.zx` 中 `Block`/`CandidateCheck` 导出类型；将 `test_doubles/random/random.state.zx` 对齐 `clock.state.zx` 本地 `RandomState` 以兼容 `std.zxcir` 并登记 `DX-128`）
    - [x] 清理 `packages/std/src/` 内部 **9 处**历史遗留 `export type Input = {}` 伪空对象入参包装：将 `url/host/idna/data/*.zx`（7 个静态表文件）收敛为直接静态常量 `export const data: string = "..."` 并同步更新 `url/host/idna/tables/*.zx` 调用点（消除函数包装与 `data({})` 调用）；将 `compress/deflate/init_scratch.zx` 与 `regex/engine/empty_stream.zx` 简化为零参 `export default function` 并同步更新各自子目录内的 `initScratch()` / `emptyStream()` 调用点

### Track B — `packages/core/src/` 拆包壳简化、纯多态 `KeyIndex<K>` 与 `Array.filled` 收敛及 `Seq<T>` Barrel 流式化

- **`--owns`**：`packages/core/src/`
- **待办任务**：
    - [x] 将 `packages/core/src/` 全部 **5 个** `0..2` 参元组/零参 `export type Input = [...] | void` 模块（`control_table/empty.zx`、`expression_table/empty.zx`、`external_table/empty.zx`、`function_table/empty.zx`、`ir/fingerprint/statement_tag.zx`）简化为具名直接参数 `export default function`
    - [x] 在 `packages/core/src/integer/key_index.zx` 提炼零运行时开销纯多态泛型索引结构 `KeyIndex<K>`、`KeyInserted<K>` 与 `KeyLookup<K>`，统一复用于 `integer/index/model.zx`（`KeyIndex<u32>`）与 `integer/wide_index/model.zx`（`KeyIndex<u64>`）（实测发现在 `main.pkg.yaml` 引入泛型函数会触发 `monomorphize` 对全部 7,090 个非泛型函数整表深拷贝与二次全量校验 `+985 MB` RSS，按 `AR-31` 登记为 `DX-130` 独立修复后再在自编译主清单内实例化泛型函数）
    - [x] 将 `packages/core/src/` 全部 **9 处**历史手写 `while: ... .length < capacity` 逐元素 `.push` 扩容循环（`bytes/index/{grow,initialize}.zx`、`bytes_index/{grow,init}.zx`、`error_effects/seen/grow.zx`、`integer/index/grow.zx`、`integer/wide_index/grow.zx`、`u64_map/{grow,init}.zx`）收敛为单次分配 `Array.filled(capacity, sentinel)`
    - [x] **跨子目录 `Seq<T>` Barrel 零分配流式化**：（1）新增 `packages/core/src/type_table/iter_names.zx`（`Seq<string>`）并经 `type_table/index.zx` Barrel 再导出 `iterNames`，将 `error_effects/expression/task_errors.zx` 升级为跨目录零中间数组流式规约；（2）新增 `packages/core/src/error_effects/bits/{known_mask,iter_errors,index}.zx`（经 `bits/index.zx` Barrel 导出单 `loop` 生成器 `iterBitErrors(bits: u64): Seq<string>` 与 `.ones_count` 计数，同步登记多 `yield` `Seq.reduce` 展开冲突 `DX-129`），重写 `error_effects/materialize.zx` 彻底消除 `s1..s11` 12 级中间 `.push` 数组与 `built.concat(in.extra)` 临时分配

---

## 主控串行集成与验收清单

- [x] 核验 `zxc format --check` 与 `zxc lint --no-comments`（IDNA Unicode SPDX 表头走 `zxc lint`）覆盖本次全部 163 个变更/新增 `.zx` 文件零诊断
- [x] 经 `scripts/run_bounded.py` 串行重编根 `zig build`（含 `std.zxcir` 与 `zxc`）及单分区 `ReleaseSmall` `zxc-bootstrap`（体积降至 `15.85 MiB` / `16,624,816 B`，净减 `16,416 B`），跑通 `std` / `core` / `compiler` 单测、`CountingAllocator` 零分配预算测试与 `BT-18` 基准回归（42 项 BVR+森林 `0` 偏差，`BT-21/22/23/30` 与 `compress_gzip`/`tasks_par` 全部达标）
- [x] 验证 7 清单 `--report-unreferenced --workspace`（`unref == 0`）、空载隔离 `smoke_stage1.py`（`12.09s / 274MB / 15.85MB PASS`）、`check_repo_rules.py`（`REPO_RULES=PASS`）与 `audit_wave.py`（`AUDIT=PASS`）
- [x] 勾选 `[x] GS-2`，归档 `wave-722.md`，更新 `HANDOFF.md`，全量提交并推送 `origin/master`
