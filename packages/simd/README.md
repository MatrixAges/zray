# simd

编译器和运行时内部使用的哈希表、字节扫描、位集与 BLAKE3 工具，不通过 `packages/std` 对外暴露。

编译时按目标 CPU 和后端选择实现。AArch64 非 LLVM 后端使用标量路径，也可用 `Scanner(true)` 和 `SimdMapWithMode(K, V, Context, true)` 强制使用标量实现。

无全局可变状态。扫描直接读取输入切片。哈希表由调用方提供分配器，切片键借用原始字节，存储期间须保持有效且内容不变。扩容或重建会使旧指针失效。首次插入时，调用方须初始化 `getOrPut` 返回的值。
