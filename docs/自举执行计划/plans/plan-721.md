# Plan 721 — `GS-1`: Outer Package (`packages/{pkgs,lint,cli}`) `packages/kit` Container Absorption & `0..3`-Param Unpack Shell Simplification

> **对应清单条目**：[todos_self_hosted.md](../../todos_self_hosted.md) `GS-1`（前置 `LG-1..4` `[x]` + `KIT-1..7` `[x]` 已全部合入 `origin/master`）
> **严格边界**：零改动官网 `packages/website/`；与删 Zig 自举迁移波严格分离（`PROD_ZIG <= 0`）；严守 [zx_codebase_generic_simplification_plan.md](../../zx_codebase_generic_simplification_plan.md) §3“三不改”禁区；3 轨 `--owns` 100% 严格互斥，所有 worker 使用 `Model="Gemini Helium (XHigh)"` + `Workspace="inherit"`，禁止运行任何 `zig build` / `zxc build` / `zxc-bootstrap`。

---

## 并发轨道与严格互斥 `--owns` 划分

### Track A — `packages/pkgs` & `packages/lint` `2..3` 参元组拆包壳清理（28 模块）

- **`--owns`**：`packages/pkgs/src/`、`packages/lint/src/`
- **待办任务**：
    - [x] 将 `packages/pkgs/src/` 全部 **20 个** `2..3` 参元组 `export type Input = [...]` 叶模块简化为具名直接参数 `export default function`（移除 `export type Input`、`export type Output` 与首行 `const [...] = in` 拆包；在 `packages/pkgs/src/metadata/text.zx` 保留 `export type Column`；遇 `import type { X as Output }` 改为直接导入 `X` 或非 `Input`/`Output` 别名）
    - [x] 将 `packages/lint/src/` 中无外部 `Input` 类型引用的 **8 个** `2..3` 参元组叶模块（`layout/attribute_required.zx`、`layout/projection/projection.zx`、`layout/render_edits.zx`、`layout/result.zx`、`source/style_input.zx`、`spacing/body.zx`、`syntax/boundaries.zx`［保留 `export type Frame`］、`syntax/spacing_header.zx`；跳过 4 参 `layout/edits.zx` 与被 `apply_edits.zx` 引用 `Input` 的 `source/edit_parts.zx`）简化为具名直接参数 `export default function`

### Track B — `packages/cli` 挂载 `kit/{lru,deque}`、手搓队列/排序/LRU 收编与 `package`+子域拆包壳清理（物理净删 3 文件 + 35 模块简化）

- **`--owns`**：`packages/cli/build/`、`packages/cli/src/cli/native_sources.zig`、`packages/cli/src/package/`、`packages/cli/src/cli/{build/lru,publication,native_sources,rx,loop_copy}/`
- **待办任务**：
    - [x] 在 `packages/cli/build/{pkg.yaml,source.zig,cache_identity.zig}` 最小化挂载 `kit/src/{deque,lru}` 与双子入口 `kit/pkg.yaml`（确保 `--report-unreferenced` `unref == 0`），同步对齐 `packages/cli/src/cli/native_sources.zig` `initEmptyStore` 的 `Deque` 初始值并保持 `.zig` 净行数 `<= 0`
    - [x] 将 `packages/cli/src/cli/build/lru/manifest.zx` 的 `O(N^2)` 列表查重截断收编至 `kit/lru`（`LruCache<string, bool>`，`create`/`put`/`iterMru`，100% 保持 `"ZXCLRU01"` 二进制格式与 MRU 顺序），并将 `list_stale.zx` 线性 `.includes` 升级为 `Set<string>` `O(1)` 判定
    - [x] 将 `packages/cli/src/package/workspace/collection/` 的 87 行手写归并排序（`sort_paths.zx` + `merge_paths.zx`）简化为内建 `copy(in.paths).sort().value`，**物理 `git rm` `merge_paths.zx`**；将目录待办栈（`queue.zx` + `next_directory.zx` + `collect.rx` + `walk.rx`）收编至 `kit/deque`（`Deque<string>` 保序前序 DFS），**物理 `git rm` `queue.zx`**，清理 `model.zx` 中废弃的 `MergePathsInput` 与 `Pending`
    - [x] 将 `packages/cli/src/cli/native_sources/collect/` 的四平行数组 `QueueState` + `Step.index` 游标收编为单结构队列：将 `enqueue_one.zx` 合并入 `enqueue_batch.zx` 并**物理 `git rm` `enqueue_one.zx`**，将 `next_queued.zx` 升级为零参出队并移除 `Step.index`
    - [x] 将 `packages/cli/src/cli/loop_copy/sort_paths.zx` 的 `O(N^2)` `.with()` 插入排序简化为内建 `copy(paths).sort().value`，并将 `packages/cli/src/cli/publication/library/disjoint.zx` 简化为 `.every(...)`
    - [x] 将归属域内其余 **35 个**无外部 `Input` 引用且 `arity <= 3` 的元组叶模块简化为具名直接参数 `export default function`（跳过 4 参 `package/archive/tar/text_field.zx` 与 FFI 导出 `rx/checking/project/initial.zx`；保留 `lock_document/decode.zx` 的 `export type Fields` 与 `workspace/collection/member_route.zx` 的 `export enum Action`）

### Track C — `packages/cli` 其余子域排序去重简化与 `2..3` 参拆包壳清理（1 处排序去重 + 40 模块简化）

- **`--owns`**：`packages/cli/src/cli/{abi,configuration,library,lint,sources,standard,watch}/`
- **待办任务**：
    - [x] 将 `packages/cli/src/cli/lint/batch/sort_dedup.zx` 的 `O(N^2)` `.with()` 插入排序简化为内建 `copy(items).sort().value` + 单趟线性去重
    - [x] 将归属域内全部 **40 个** `2..3` 参元组叶模块简化为具名直接参数 `export default function`（跳过 `arity >= 4` 的 `standard/path/{append,rewind,skip}.zx`；保留 `standard/path/select.zx` 的 `export type Part` / `Selection` 与 `watch/driver/observation.zx` 的 `export type Entry`；严守 §3“三不改”禁区保留 `same_manifest/*.zx` 具体业务字段比较，并将 `optional_strings.zx` 对 `./strings` 的调用简化为直接双参 `strings(left, right)`）

---

## 主控串行集成与验收清单

- [x] 核验 `zxc format --check` 与 `zxc lint --no-comments` 覆盖 `packages/{pkgs,lint,cli}/src` 全部零诊断（同步清理 `packages/genz/src/analysis/uniqueness/order/placement/expr_taint.zx` 存量未引用常量 `taint_both` 保持全工作区 `unref == 0`）
- [x] 经 `scripts/run_bounded.py` 串行编译根 `zig build`（含 `zxc` CLI）与增量 `zxc-bootstrap`（因 `packages/lint/src/` 参与编译器构建），跑通 `pkgs`、`lint`、`cli` 单测与端到端回归
- [x] 验证 `--report-unreferenced --workspace`（`unref == 0`）、`smoke_stage1.py`（墙钟/RSS/体积无退化）、`check_repo_rules.py`（`REPO_RULES=PASS`）与 `audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS`）
- [x] 勾选 `[x] GS-1`，归档 `wave-721.md`，更新 `HANDOFF.md`，全量提交并推送 `origin/master`
