# Wave 612: `CZ-2` 分片 `errReturn` 修复与字面量/@as 精简 + `CZ-4` `zx_shape` 去重与 `zx.mem` 按需裁剪

**结论**：修复 `NamespaceType` 分片单元漏掉 `zx_abi.zx.errReturn` 导致 `11,990` 处错误返回块回流的问题，在降级期对同类型整数字面量与常量移位实现安全 `@as` 消除，落地 `zx_shape_*` 结构去重与 `zx.mem` 四能力 IR 按需裁剪并清零 3 项未引用条目；`stage2 == stage3` 逐字节一致，3× 空载 `smoke_stage1.py` **`wall=10.47s`（优于 `w611` `10.48s`）**、`main` `@as(` **`-20.2%`**、`blake3`/`alloc_churn` `.abi.zig` 各净减 **`-19,441 B`**。

- **结构指标**：`stage2 == stage3` 逐字节一致（`17,565,392 B / 16.75 MB`，`SHA-256 caab4f0dd5dfabbce6095e490db347ca7a67ab4f3fe577475e12d1246d7373c6`）；3× 空载 `smoke_stage1.py` **`wall=10.45s / 10.42s / 10.53s`（avg `10.47s` vs `w611` `10.48s`）、`max_rss=268 / 270 / 267 MB`（avg `268.3 MB` vs `w611` `265.0 MB`）、`ast_check=PASS`**；`main/part_{0..3}/functions.zig` **`441,459 L` / `26.57 MB`（`ebN:=0`、`errReturn=12,008`、`@as(=51,685`）**；`blake3_16mb` `.abi.zig` **`61.46 -> 42.02 KB`**、`alloc_churn_mixed` `.abi.zig` **`73.34 -> 53.90 KB`**，`unref=0`。
- **核心改动**：
    - `CZ-2` 分片 `errReturn` 修复：`helper_mode.zx` 在单声明 `NamespaceType` 常量时深入 `namespace_type_start..+len` 检出 `zx_abi`/`zx`，同步更新 `expand_chunks.zx` 与 `selection/{ranges,indices,slices}.zx`，`ebN:` 由 `11,990` 归 `0`。
    - `CZ-2` 降级期去 `@as` 与常量移位：`evaluate/binary/request.zx` 与 `operators/{model,shift}.zx` 按 IR 真实同位宽标量安全单侧剥离正整数字面量 `@as`，并对位宽内常量移位省略 `@truncate`/`@as(u6, ...)`（`main` `@as(` **`64,780 -> 51,685`**）。
    - `CZ-4` 结构去重与 `zx.mem` 裁剪：`shape/{walk,model,emit/build}.rx` 启用后序规范键去重复用 `zx_shape_*`；`mem_runtime/program_needs_mem.zx` 与 `emit_{fixed_len,copy,eql,order,sort}.rx` + `types/definitions/mem.rx` 按 IR 需求分四能力裁剪 `zx.mem` 并按需抑制 `use_simd`/`Vec16`。
    - 未引用清理与回归：删除 `uniqueness/order/traverse.rx` 与两处未引用导出类型并在 `cz1_compact_codegen_test.zig` 追加 7 项回归测试。
- **验证与摘要**：`test-cz1`、`test-zc-zero-copy`、`test-bt16`、`test-bt17`、`test-state`（120/120）、`test-map-set`、`test-integer-widening`、`test-literals-patterns`、`test-types-sharding`、`test-compaction-lexer`、`test-standard-bytes-scan`、`test-standard-path`、`test-mut`、`test-standard-resources`（HTTP 70/70 + stdio 50/50）、根构建、`compiler Debug -p0 & test`、`pkgs`、`cli test`、`format:check`、`test:rules`（58/58）、`--report-unreferenced-bin`（0 违例）及 `audit_wave.py --wave-gate` 全绿。
