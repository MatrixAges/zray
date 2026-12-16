# simd

编译器和运行时内部使用的哈希表、字节扫描、位集与 BLAKE3 工具，不通过 `packages/std` 对外暴露。

编译时按目标 CPU 和后端选择实现。AArch64 非 LLVM 后端使用标量路径，也可用 `Scanner(true)` 和 `SimdMapWithMode(K, V, Context, true)` 强制使用标量实现。

无全局可变状态。扫描直接读取输入切片。哈希表由调用方提供分配器，切片键借用原始字节，存储期间须保持有效且内容不变。扩容或重建会使旧指针失效。首次插入时，调用方须初始化 `getOrPut` 返回的值。

## 面向 FS-2 语言级 SIMD 原语的迁移接口契约

| 内部原语                     | 内部用途                                                      | FS-2 目标操作                                                       |
| ---------------------------- | ------------------------------------------------------------- | ------------------------------------------------------------------- |
| `SimdScanner`                | `core` 的 UTF-8 校验先判断是否全为 ASCII                      | 用 `Vec<u8, N>` 加载字节，比较后归约或提取匹配位掩码                |
| `SimdMap` / `ControlGroup`   | `core` 的字符串驻留表、`compiler` 的名称与上下文查找          | 广播指纹，与整组控制字节比较，用位掩码定位候选槽                    |
| `DenseBitSet` / `SimdBitSet` | `core` 的原生引用标记、`compiler` 的模块可达性分析            | 批量加载位集，按位运算后写回，归约判断是否有置位                    |
| `SimdBlake3`                 | 对接 `compiler` 的内容缓存与 `cli` 的构建指纹，兼容哈希写入器 | 用 `Vec<u32, N>` 重排并并行处理分块，保持合并顺序和 32 字节摘要不变 |

`Vec<T, N>` 提供按通道加载、存储、广播和重排（`load`、`store`、`splat`、`shuffle`）。后端将 `bitmask` 和 `reduce` 映射到 NEON 或 AVX2。当 `has_working_vector_reduce == false` 时，四类原语都在 `comptime` 选择标量实现。

迁移必须满足以下条件：

- `packages/std/src/bytes/*` 和 `packages/std/src/crypto/blake3.zig` 保持独立，不导入 `packages/simd`。面向用户的 `std:*` 不暴露 `mutable_opaque`，不引入任何越界接口。
- 6 份清单的生成结果均须逐字节一致（`PARITY_EXACT`），所有权审计须为 `[ownership-audit] total=0`，`-fno-llvm` 下的标量结果须与向量结果一致。
