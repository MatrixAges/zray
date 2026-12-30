# Wave 698 — `KIT-3`（域 II 有序树、跳表、区间聚合与稠密矩阵）

结论：完成 `KIT-3`（`packages/kit` 新增 **113** 个纯 `.zx` 文件，累计 **21 类 / 263 `.zx`**，零 `.zig`/`.d.zx`/`zig:*`/`memory.*`/注释），`test-kit-pilot` / `test-kit-containers` / `test-kit-ordered` 全绿，**21/21** 项四方基准 `0` 校验和偏差，6 个新行 `--emit-zig` 全量产出。

- **Tests**: `test-kit-pilot` 2/2 PASS、`test-kit-containers` 2/2 PASS、`test-kit-ordered` 2/2 PASS（6.48s）；`format:zray:check` PASS、`zxc lint --no-comments` PASS。
- **Benchmarks (`zray_fast` vs `Blood` / `Zig`, `Rust` skipped)**: `fenwick_prefix` `2.474ms` (`0.65x`/`1.03x`, RSS `3.00MiB`), `ordered_map_btree` `2.323ms` (`1.06x`/`1.12x`, RSS `3.83MiB`), `skip_list_ordered` `3.336ms` (`1.11x`/`1.18x`, RSS `7.08MiB`), `ordered_set_rank` `3.611ms` (`1.18x`/`1.31x`, RSS `4.41MiB`), `segment_tree_lazy` `19.986ms` (`1.21x`/`1.63x`, RSS `5.16MiB`), `matrix_ikj_mul` `1.348ms` (`2.92x`/`1.43x`, RSS `3.58MiB`) — `failures=0 checksum_mismatches=0`.
- **Gate**: `PROD_ZIG=+0`、`SEED_NET=+0`、`packages/website/` 与 `packages/compiler`/`packages/genz` 零改动。

- 域 II 扁平池有序结构（依 `LG-1..4` 铁律 3 采用 `i64` 有序键 + 泛型 `<V>` 载荷、扁平 stride 数组）：`ordered_map`（22f, `B=8` 名次 B-Tree）、`ordered_set`（23f, 含集合并交差）、`skip_list`（16f, splitmix64 `p=1/4` + 精确 `span`）。
- 域 II 区间与矩阵结构：`fenwick_tree`（14f, `i64`+`f64`, `O(N)` 建树 + 倍增 `lowerBound`）、`segment_tree`（17f, AtCoder 非递归懒标记 + `active_len` 护垫叶）、`matrix`（21f, `32x32` 分块转置 + `i-k-j` 乘法 + 部分主元 `determinant` + `IntMatrix`）。
- 集成与修复：修正 5 个生成器文件早退 `return` 与 4 处无类型 `null` 三元，补充 3 处 `delete_key.zx` 只读局部绑定避免 `mut` 重叠借用。
- 四方基准探针（留待 `KIT-6`）：`skip_list_ordered` 临时数组 RSS（`7.08` vs `3.98MiB`）、`matrix_ikj_mul` NEON/别名向量化差距（`1.348` vs `0.461ms` Blood / `0.943ms` Zig）与 `segment_tree_lazy` 懒下推（`19.986` vs `12.276ms` Zig）。
- 接入 `packages/kit/pkg.yaml`（21 exports）、`packages/test/build.zig`（`test-kit-ordered`）与 `benchmarks/kit_4way/{zray,blood,zig,rust}/` + `scripts/run_kit_bench.py`。
