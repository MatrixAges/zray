# Plan 528 — Pure-ZX `std:path` & `std:zlib` (+ Zstd), CLI `-2 commit` / `-2 .state.zx`, `genz` `body.zig` Absorption

## 目标与门禁

- 门禁：`--wave-gate`（生产 `.rx`/`.zx` 新增 `>= 3,000` 行，有效新增 `>= 1,500` 行，零注水；`PROD_ZIG` 净降、`pub fn commit(` `-2`、`.state.zx` `-2`、`entries.zig` `+0`、`unref == 0`、四类越界零新增）
- `STAGE0`：`.zig-cache/verification-tmp/w527-stage3/bin/zxc-bootstrap`（`12.45 MB`，SHA-256 `51e3ee27d7b9099913aac1fd5092e2705067bad93e49a2433f27dbdf215fd90b`）
- 本波仅在主工作区使用严格互斥 `--owns` 并发 3 个 `self` 子代理，子代理严禁运行 `zig build` 或无路径 `zxc format --write`。

## 并发轨道与任务清单

### Track 1 — `std:path` 纯 ZX 迁移（`--owns`: `packages/std/src/path/` 下新建 `.zx` / `*.const.zx`，暂保留现有 `.zig` 供 `w527-stage3` 编译 `compiler`/`cli`，下一波升级 `stage0` 后统一删除 7 个 `.zig` `-2,723L`）

- [x] 对齐 `packages/std/interfaces/path.d.zx` 实现平台无关纯 ZX `packages/std/src/path/index.zx`（`Parts`、`isAbsolute`、`basename`、`dirname`、`extname`、`parse`、`format`、`normalize`、`join`、`resolve`、`relative`）
- [x] 内部通过 `import os from "std:os"` 判定平台（禁止分平台子路径导出与平台入参）
- [x] 迁移 `syntax`、`normalize`、`join`、`parse`、`format`、`resolve`、`relative`、`lowercase` 及 `unicode/{mapping,properties}.const.zx`（使用 `export const` 静态标量数组与 `0x...` 十六进制字面量）

### Track 2 — `std:zlib` + RFC 8878 Zstd 纯 ZX 迁移（`--owns`: `packages/std/src/zlib/` 下新建 `.zx` / `*.const.zx`）

- [x] 对齐 `packages/std/interfaces/zlib.d.zx` 实现 `packages/std/src/zlib/index.zx`（`gzip`/`deflate`/`deflateRaw`/`*With`/`gunzip`/`inflate`/`inflateRaw`/`zstdDecompress`）
- [x] 压缩路径校验压缩级别（`-1`、0–9）并委托 `std:compress`
- [x] 解压路径委托 `std:compress` 并严格对齐 `std:zlib` 错误标签、`max_output_length`、多成员 gzip、CRC32/Adler32/ISIZE 与尾随垃圾校验
- [x] 实现纯 ZX RFC 8878 `zstdDecompress`（多帧/可跳过帧、FHD/窗口/内容大小校验、Raw/RLE/Compressed 块、Raw/RLE/Huffman/Treeless 字面量、FSE 序列解码与重复偏移、xxHash64 校验）

### Track 3 — CLI `-2 pub fn commit(` / `-2 .state.zx` 与 `genz` `body.zig` 吸收（`--owns`: `packages/cli/src/cli/compilation/`、`packages/cli/src/cli/toolchain.zig`、`packages/cli/src/cli/toolchain/`、`packages/genz/src/zx/functions/body.zig`、`packages/genz/src/analysis/functions/body/`）

- [x] 重构 `library_public_proof` 为纯返回值循环，移除 `LibraryProof` 与 `pub fn commit(`，删除 `effect.state.zx`/`submit.zx`/`accepted.zx`
- [x] 移除 `toolchain.zig` `StoreHost` 与 `pub fn commit(` 及 `staging.state.zx`/`record_staging.zx`，按阶段返回值直接记录 staging lease
- [x] 将 `packages/genz/src/zx/functions/body.zig` 内纯分析逻辑（`tx_op`、`effectiveMode`、`atomicMask`、`buildCommitApply`、`dispatch_has_payload`）吸收进既有 `LowerFunctionBody` ZX 模块（不新增 `entries.zig` / `.state.zx` / `mutable_opaque`）

## 主控集成与验收清单

- [x] 回收并清理 3 个子代理
- [x] 将 `packages/std/modules.json` 中 `std:zlib` 切为 `kind: "source"`，清理 `packages/std/src/root.zig` 与 `packages/compiler/build/standard_types.zig` 引用，物理删除 `packages/std/interfaces/zlib.d.zx` 与 `packages/std/src/zlib/**/*.zig`（8 个 `.zig`）
- [x] 新增 `packages/test/build/zlib_zx_impl.zig` 与 `packages/test/tests/standard/resources/zlib/{compile_zx_zlib.zig,zx_zlib_bridge.zx,zx_impl.zig}`，保持全部 `zlib` 断言不变并改跑纯 ZX `std:zlib`
- [x] 将 `packages/std/modules.json` 中 `std:path` 切为 `kind: "source"`，并在 `packages/compiler/build/standard.zig` 将 `"std:path"` 加入 `bootstrap_modules`
- [x] `zxc format --write`（按路径）+ `node scripts/format.mjs --check` + 串行构建并测试 `compiler` / `pkgs` / `cli`
- [x] 运行 `zxc lint`、`test-zlib`、`test-standard-resources`（含 `zlib-resources` 与 Zstd/OOM）、`test-standard-runtime`（含 `standard/path/posix/*`）、`test-standard-path`、`test-toolchain`、`test-library-publish`、`test-state-runtime`（33/33）、`test-genz-mem-lowering`、`test-standard-compress-app`
- [x] 运行 `--report-unreferenced --workspace --fail-on-findings`（`manifests=7 files=0 exports=0`）、`check_repo_rules.py`、冷却 15s 后独立运行 `smoke_stage1.py`（`wall=11.27s max_rss=356MB bin=12.47MB STAGE1_SMOKE=PASS`）
- [x] 更新 `wave-528.md`、`HANDOFF.md`、`todos_self_hosted.md`（无波次号），`git add -A`，通过 `audit_wave.py --base HEAD --wave-gate --check-serve`，英文 `feat(...)` 提交并推送
