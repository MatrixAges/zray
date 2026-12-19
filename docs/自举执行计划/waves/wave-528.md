# Wave 528：纯 ZX 自举 `std:zlib`（含 Zstd）与 `std:path`，清理两处 CLI `commit` 回调并吸收 `genz` `body.zig`

**结论**：对照 [plan-528.md](../plans/plan-528.md) 完成三轨并发自举迁移并物理删除 `std:zlib` 全部 8 个 `.zig` 文件（`interfaces/zlib.d.zx` 一并移除）、2 处 CLI `pub fn commit(` 及 2 个 `.state.zx`；`std:path` 纯 ZX 源码（含 Unicode 17.0.0 静态表）已切入 `kind: "source"` 并加入 `bootstrap_modules`（保留旧 `.zig` 供当前 `stage0` 过渡编译，下一波升级 `stage0` 后统一删除 7 个 `.zig` `-2,723L`）。

- **Smoke（隔离单测，红线 `1200MB / 12.00s / 13.00MB`）**：`wall=11.27s max_rss=356MB bin=12.47MB`（`infer=2923ms emit=6219ms write=337ms`；仅较 `w527-stage3` 的 `12.45MB` 微增 `+0.02MB`），`STAGE1_SMOKE=PASS`。
- **Verify**：`compiler`（`bootstrap-stage test` `ReleaseSmall`）、`pkgs`（`ReleaseSmall`）、`cli`（`ReleaseSafe`）、`zxc lint`、`format.mjs --check`、`REPO_RULES=PASS`、`--report-unreferenced --workspace --fail-on-findings`（`manifests=7 files=0 exports=0 reachable=13348/13359`）全绿。
- **Test Suites**：`test-zlib`（1,000+ JSONL 边界与压缩测试，纯 ZX `std:zlib`）、`test-standard-resources -j1`（含 `zlib-resources` 的 Zstd 与全量 OOM 泄漏测试、`std:http` 70/70、`stdio` 50/50；同步移除 `packages/test/build.zig` 残留失效项 `"json"`）、`test-standard-path`（2/2）、`test-standard-runtime -j1`（含纯 ZX `std:path` 全量用例）、`test-state-runtime -j1`（33/33）、`test-toolchain`（8/8）、`test-library-publish`、`test-standard-compress-app`、`test-genz-mem-lowering` 全过。
- **关键改动**：
    1. `packages/std/src/zlib/`：新增纯 ZX 压缩（委托 `std:compress`）、有界解压（复用 `crc32`/`adler32`/`parseGzipHeader` 并严格对齐 `max_output_length` 与错误标签）与完整 RFC 8878 Zstd 解压；新增 `zlib_zx_impl.zig` 测试桥并物理删除 `packages/std/interfaces/zlib.d.zx` 与 8 个 `packages/std/src/zlib/**/*.zig`。
    2. `packages/std/src/path/`：新增平台无关纯 ZX 实现（23 个文件 / 2,263 行，内部 `std:os.platform()` 判定，Unicode 17.0.0 静态表用 `export const` + `0x...`），`modules.json` 切为 `kind: "source"` 并纳入 `bootstrap_modules`。
    3. `packages/cli/`：`library_public_proof` 与 `toolchain_locked_cache` 改为纯返回值循环/状态传递，移除 `LibraryProof` / `StoreHost` 两处 `pub fn commit(`、2 个 `.state.zx` 及 4 个旧附属文件。
    4. `packages/genz/`：`transaction_plan.zx`/`apply_plan.zx`/`resolve_tx_plan.zx`/`lower_with_plan.rx` 吸收 `body.zig` 纯事务与分发分析逻辑（`body.zig` 净删 `-93L`），同步更新 `fmv/{lower_request,recognize}.zx`。
- **关键修复**：清理 `std:zlib` 7 个文件中循环内 `throw`、修正 `fse_decode.zx` 共享列表冲突为扁平单循环状态、`huffman_decode.zx` `last_weight` 窄化与 `genz/analysis/functions/body` 可选嵌套对象更新。
