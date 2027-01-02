# Plan 732 — `DX-139` + `DX-140` + `DX-141` `genz` 原地 BFS 收敛、无符号窄化证明增强与 `u8[]` 键三档 `UmbraStr` 视图修复

## 1. 目标与前置依赖核查

- **任务来源**：[docs/todos_self_hosted.md](../../todos_self_hosted.md)
    - `DX-139`（前置：`DX-138` `[x]`；零新公开语法、零新增生产 Zig）：将 `genz` 最后两处 `children({ types, id, deep: true })` BFS（`analysis/state/duplicates.zx` 与 `analysis/types/closure/walk.zx`）升级为零分配 `childSlice`/`isUnary` 原地 `mut` BFS，抽取共享 `analysis/types/bfs_enqueue.zx` 并复用至 `store_boxed.zx`。
    - `DX-140`（前置：`DX-137` `[x]`；零新公开语法、零新增生产 Zig）：合并 3 个偏碎的无符号窄化辅助文件（`unsigned_narrow_{bound,peel,push}.zx` → `unsigned_narrow_lookup.zx`）；补齐三元 `min`/夹紧模式（`a < b ? a : b` 等）与精确常量减法（`ub_l - k`）的上界证明（含 fail-closed 负例）；清理 `std` 中现阶段可证明的 `integers.narrow*` 与 `.try_u*.or_zero` 冗余（严格保证可由固定 `stage0` `w731-stage3` 正常编译，新证明器特性集中在测试套件验证）。
    - `DX-141`（零新公开语法、零新增生产 Zig）：抽取单一共享的 `isUmbraKeyElement` / `isUmbraKeyList` 判定（统一覆盖 `string` 与 `u8[]`），替换前端 `lowering/source.zx` 与 `genz` 5 处平行检查并消除两份重复 `isStringList`；打通 `Set<u8[]>.values` 与 `Map<u8[], V>.keys` 在 `state_active` 下的 `read/list.zx`（`readRepresented`）与 `transform/execute/umbra_capture.zx`（`inlineStored` + `emitBorrowed`）三档 `UmbraStr` 视图，并在 `columnar_map_views_test.zig` 增补完整编译与运行时验证。
- **共享辅助归属清单（`AR-31`）**：
    - `packages/genz/src/analysis/types/bfs_enqueue.zx`（`BfsBuf`、`enqueueUnique`、`enqueueSlice`、`enqueueChildren`）唯一归属 **Track A**。
    - `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_lookup.zx`（合并 `lookupLoopBound`、`peelCapture`、`pushChild`）及 `unsigned_narrow_{scalar,upper_bound,binary}.zx` 唯一归属 **Track B**。
    - `packages/genz/src/analysis/collections/filter_fusion/is_umbra_key.zx`（`isUmbraKeyElement`、`isUmbraKeyList`）唯一归属 **Track C**。
- **生产 `.zig` 净行数预算**：本波为纯 `.zx` / `.zig` 单测收口（`PROD_ZIG: +0/-0 NET=+0`）。

## 2. 严格互斥并发轨道（3 轨 `Gemini Hydrogen (High)`，`Workspace="inherit"`）

### Track A — `DX-139`：`genz` 原地 `mut` BFS 收敛与共享入队辅助

- **`--owns`**：
    - `packages/genz/src/analysis/types/bfs_enqueue.zx`（新建）
    - `packages/genz/src/analysis/types/index.zx`
    - `packages/genz/src/analysis/types/closure/walk.zx`
    - `packages/genz/src/analysis/state/store_boxed.zx`
    - `packages/genz/src/analysis/state/duplicates.zx`
- **待办清单**：
    - [x] 新建 `packages/genz/src/analysis/types/bfs_enqueue.zx`，导出 `BfsBuf` 与默认 `bfsEnqueue`（复用 `core/type_table` `childSlice`/`isUnary`/`Kind`）并经 `types/index.zx` 导出，在 `store_boxed.zx` 改用共享辅助、移除本地重复实现。
    - [x] 改造 `packages/genz/src/analysis/types/closure/walk.zx`，移除 `children({ ..., deep: true })` 与 `.slice()`，改为 `mut bfs: BfsBuf` 原地下标推进循环。
    - [x] 改造 `packages/genz/src/analysis/state/duplicates.zx`，移除两处 `children({ ..., deep: true })` 及冗余切片状态字段，改为 `childSlice`/`isUnary` 原地 `mut` BFS 与逆序压栈 DFS 辅助，确保全仓 `children({ ..., deep: true })` 归零。

### Track B — `DX-140`：无符号窄化辅助合并、三元夹紧/常量减法证明与 `std` 窄化清理

- **`--owns`**：
    - `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_lookup.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_bound.zx`（删除）
    - `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_peel.zx`（删除）
    - `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_push.zx`（删除）
    - `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_scalar.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_field.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_upper_bound.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_binary.zx`
    - `packages/std/src/regex/char_class/to_byte_set.zx`
    - `packages/std/src/bitset/array/to_runs.zx`
    - `packages/std/src/bitset/bitmap/pop_count.zx`
    - `packages/std/src/bitset/bitmap/rank.zx`
    - `packages/std/src/float_std/decimal.zx`
    - `packages/std/src/compress/deflate/bitwriter/emit_stored_block.zx`
    - `packages/std/src/compress/deflate/bitwriter/flush_bits.zx`
    - `packages/std/src/compress/deflate/bitwriter/flush_to_byte.zx`
    - `packages/std/src/compress/deflate/bitwriter/put_bits.zx`
    - `packages/std/src/compress/deflate/gzip.zx`
    - `packages/std/src/compress/deflate/huffman/fill_codewords.zx`
    - `packages/std/src/compress/framing/verify_gzip_trailer.zx`
    - `packages/std/src/compress/framing/wrap_zlib.zx`
    - `packages/std/src/crypto/aead/chacha/crypt.zx`
    - `packages/std/src/crypto/aead/chacha/poly1305_tag.zx`
    - `packages/std/src/crypto/aead/gcm/crypt128.zx`
    - `packages/std/src/crypto/aead/gcm/crypt256.zx`
    - `packages/std/src/crypto/aead/gcm/ghash.zx`
    - `packages/std/src/crypto/aead/tag_bytes.zx`
    - `packages/std/src/crypto/aead/verify_tag.zx`
    - `packages/std/src/crypto/hash/sha256_finish.zx`
    - `packages/std/src/crypto/hash/sha256_put_byte.zx`
    - `packages/std/src/crypto/hash/sha512_put_byte.zx`
    - `packages/std/src/crypto/kdf/append_digest256.zx`
    - `packages/std/src/crypto/kdf/append_digest512.zx`
    - `packages/test/tests/ergonomics/integer_widening_test.zig`
- **待办清单**：
    - [x] （边界调整：因 ZX 强制单 `.zx` 文件仅允许一个 `export default function`、`unsigned_narrow_{bound,peel,push}.zx` 各自有独立多处调用方且应避免人造联合分发器，保持 `unsigned_narrow_{bound,peel,push}.zx` 为独立单职责模块，并在 `todos_self_hosted.md` 同步修正表述。）
    - [x] 在 `unsigned_narrow_{scalar,upper_bound}.zx` 补齐三元 `min`/夹紧模式（`exprs.rhs[node]` 条件经 `samePureExpr` 识别后取 `min(ub_y, ub_n)`，否则保守取 `max`）；在 `unsigned_narrow_binary.zx` 补齐减法精确右常量收缩（`ub_l >= k ? ub_l - k : 0`）。
    - [x] 清理 `std` 中可由固定 `stage0` 直接证明的 `integers.narrow*`（`to_byte_set.zx`、`to_runs.zx`、`pop_count.zx`、`rank.zx`）与显式掩码/移位/`.mod 10` 的 `.try_u*.or_zero` 冗余（`decimal.zx`、`compress/*`、`crypto/*`）。
    - [x] 在 `packages/test/tests/ergonomics/integer_widening_test.zig` 增补三元 `min`/夹紧、常量减法、字节掩码移位、`ones_count` 正例与 `max`/跨变量三元/越界减法 fail-closed 负例。

### Track C — `DX-141`：`u8[]` 键 `UmbraStr` 三档视图修复与 `isStringList` 去重

- **`--owns`**：
    - `packages/compiler/src/zx/analysis/analyzer/collections/lowering/source.zx`
    - `packages/genz/src/analysis/collections/filter_fusion/is_umbra_key.zx`（新建）
    - `packages/genz/src/analysis/collections/filter_fusion/index.zx`
    - `packages/genz/src/analysis/expressions/evaluate/operator.zx`
    - `packages/genz/src/analysis/expressions/read/prepare.zx`
    - `packages/genz/src/analysis/expressions/read/list.zx`
    - `packages/genz/src/analysis/transform/execute/detect_umbra_source.zx`
    - `packages/genz/src/analysis/transform/execute/umbra_capture.zx`
    - `packages/genz/src/analysis/uniqueness/order/expression_allocates.zx`
    - `packages/genz/src/analysis/uniqueness/order/placement_candidate.zx`
    - `packages/test/tests/collections/columnar_map_views_test.zig`
- **待办清单**：
    - [x] 新建 `is_umbra_key.zx`（导出默认 `isUmbraKey` 并经 `filter_fusion/index.zx` 再导出），统一覆盖 `scalar_string` 与 `Kind.List(scalar_u8)`，替换 `evaluate/operator.zx`、`read/prepare.zx`、`transform/execute/detect_umbra_source.zx`、`expression_allocates.zx` 与 `placement_candidate.zx` 全部 5 处检查并删除两份重复 `isStringList`。
    - [x] 更新 `compiler/.../collections/lowering/source.zx` 的 `detectUmbraDirect`，支持 `elem_type == type_id_string` 与 `Kind.List(type_id_u8)`。
    - [x] 在 `read/list.zx`（Tier 1 索引命中 `Property.Represented` 时走 `readRepresented`）与 `transform/execute/umbra_capture.zx`（`state_active && inlineStored` 时将 `asSlice()` 经 `emitBorrowed` 包装为 `StateList(u8)`）打通 `state_active` 下 `u8[]` 键元素表示。
    - [x] 在 `columnar_map_views_test.zig` 增补 `Set<u8[]>.values` 与 `Map<u8[], u64>.keys` 三档视图与 `state_active` 编译运行单测。

## 3. 串联验证与交付

- [x] 主控串行运行根 `zig build -Dgenerated-partitions=4`、`packages/compiler` 单测、`test-state`、`test-map-set`、`test-ergonomics`、`test-standard-regex`、`test-standard-bitset`、`test-standard-float`、`test-standard-compress`、`test-standard-core-resources`、`test-kit-persistent`。
- [x] 单分区 `ReleaseSmall -Dgenerated-partitions=0` 构建并空闲隔离运行 `scripts/smoke_stage1.py --profile release-small-mono`（确认 `STAGE1_SMOKE=PASS`、`wall_curve`/`rss_curve` 通过、`unref == 0`）。
- [x] 运行 `check_repo_rules.py` 与 `audit_wave.py --base HEAD --wave-gate --check-serve`，勾选 `todos_self_hosted.md`（`DX-139`、`DX-140`、`DX-141`）与本计划清单，写 `wave-732.md` 并更新 `HANDOFF.md`，全量提交并推送 `origin/master`。
