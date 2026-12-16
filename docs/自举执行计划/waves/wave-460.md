# Wave 460: CB-2e 试点 4 — `SimdBlake3` 接入缓存指纹与 `FS-2` SIMD 迁移契约（收口 `CB-2`）

**结论**：完成 `[x] CB-2e` 并收口 `[x] CB-2`：为 `SimdBlake3` 补齐 `Options`/`init(.{})`/类型级 `digest_length` 与分块哈希写入器一致单测；将编译器驻留文件摘要、求解器缓存、CLI 原生构建指纹及 `cache-identity` 宿主机工具迁至 `SimdBlake3`，并在 `packages/simd/README.md` 沉淀面向 `FS-2` 语言级 SIMD 原语的迁移契约；`6` 份核心清单输出与 `w454-stage3` 逐字节完全一致，`[ownership-audit] total=0` 与全量测试全绿；同步更新 `AGENTS.md` 与 `ORCHESTRATOR.md` 回复及子代理调度约定。

- **Smoke**: `bin=12.81 MB`, `wall=9.87s`, `max_rss=335MB`（`w460-stage1` 自 `w454-stage3` 编出；`infer=2697ms`、`emit=5765ms`、`write=324ms` 较基线持续微降，`STAGE1_SMOKE=PASS`）
- **Parity**: `compiler/{main,execution,host,io}.json` 与 `cli/{main,execution}.json` 共 `6` 份清单由 `w454-stage3` 与 `w460-stage1` 独立产出并逐字节对比（排除 `.zxc-inputs` 版本戳），生成物与 `.zxc-files` 完全一致（`PARITY_EXACT=PASS`）且 `[ownership-audit] total=0`
- **Verify**: `packages/simd` `Debug`/`ReleaseSafe`、`packages/compiler test-rx`、`packages/cli`（含宿主机 `SimdBlake3` 版 `cache-identity`）、`packages/test`（`test-arena`, `test-standard-cli`, `test-rx-cli` 0 fail）、`pnpm run test:rules 49/49`、`REPO_RULES=PASS`、`AUDIT=PASS`

## 核心改动

- **`SimdBlake3` 接口对齐与 `FS-2` 契约（`packages/simd/src/blake3.zig`, `packages/simd/tests/blake3_test.zig`, `packages/simd/README.md`）**：新增 `Options`、`init(.{})` 与类型级 `digest_length`，补齐 `std.Io.Writer.Hashing`（SIMD/标量双路径 vs 标准库）5 档分块一致性单测，梳理 4 类 SIMD 原语至 `FS-2` `Vec<T, N>` 的迁移边界。
- **缓存与指纹摘要接入（`packages/compiler/build/resident/files.zig`, `compiler/src/verification/solver/cache.zig`, `cli/src/cli/build/native.zig`, `cli/build/{cache_identity.zig,cache_identity/digest.zig}`）**：保持输入编码顺序和 32 字节摘要格式不变，将宿主机/编译器内部 BLAKE3 计算统一切换至 `SimdBlake3`（`cache-identity` 通过 `b.graph.host` 引入 `simd` 保障交叉编译）。
- **Diff**: 8 份代码/文档 + 规则同步，零 `@ptrCast`、零源码内联 `test`、零 `--serve` 或 worktree 残留。
