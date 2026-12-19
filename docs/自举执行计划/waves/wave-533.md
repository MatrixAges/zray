# Wave 533：`FS-1` 剩余 5 个纯值标准库模块全迁纯 ZX

**结论**：对照 [plan-533.md](../plans/plan-533.md) 依托 `w532-stage3` 的 `FS-2a` 原语，将 `std:float`、`std:encoding`、`std:integer`、`std:string`、`std:bytes` 共 5 个纯值标准库模块全部迁至自包含纯 ZX（101 个新 `.zx` 文件，`prod_add=+6061`、`EFF_RX_ZX=+3534`），在 `packages/std/modules.json` 切换为 `"kind": "source"` 并接入 `bootstrap_modules` 与 `cache_identity.zig`，保留旧 `.zig`/`.d.zx` 供下一波三阶段不动点晋升后统一退场收口 `FS-1`。

- **PoW（`--wave-gate`）**：`AUDIT=PASS POW=PASS`（`EFF_RX_ZX=+3534`，`prod_add=+6061`，`eff +3948/-414`，`raw +6061/-425`，`net +5636`，`new_files=101`，`PROD_ZIG +11/-1 NET=+10`，`unref=0f/0e`，`SEED_NET=+0`，零越界/零回退）
- **模块覆盖**：
    - `std:float`（`packages/std/src/float_std/`，16 文件）：9/9 接口，含自包含 IEEE-754 快速路径 + Eisel-Lemire + 十六进制浮点 + 768 位高精度十进制慢路径；同步更新 `src/float/*.zx` 使用 `.toF64Bits`/`.toF32Bits`。
    - `std:integer`（`packages/std/src/integer/`，19 文件）：`Wide64` 与 17/17 接口（含 exact `Wyhash` 与 `std.fmt.parseInt` 语义对齐）；`narrow_append.zx` 新增源码模块回退保持 `C3` 语义 lint。
    - `std:encoding`（`packages/std/src/encoding_std/`，10 文件）：8/8 接口（SIMD Base64/Hex、RFC 3629 UTF-8 校验）；`src/encoding/*.zx` 直用 `.unsafeUtf8String`；`imported/enter/enter.zx` 保持 `trustValidatedUtf8Slice` 仅限 `std/src/`。
    - `std:string`（`packages/std/src/string/`，16 文件）：14/14 接口（SIMD 查找、`replaceAll` 零匹配借用、`lines` 空串返回 `[""]`）。
    - `std:bytes`（`packages/std/src/bytes/**/*.zx`，40 文件）：38/38 接口 + 内部 `wyhash.zx`（与 `fast.zig` 逐位一致、SIMD 加速、LE/BE/native 读取器）。
- **Verify**：`w532-stage3` 下通过 `compiler`（`bootstrap-stage test` `ReleaseSmall`）、`pkgs`（`ReleaseSmall`）、`cli`（`install test -j1` `ReleaseSafe`）、`test-standard-resources -j1`（HTTP 70/70、stdio 50/50 及全套纯 ZX 标准库）、`test-standard-runtime -j1`、`test-ergonomics -j1`（13/13）、`test-toolchain`（8/8）、`test-library-publish`、`unref=0`（`reachable=13541/13360`）、`REPO_RULES=PASS` 与 `format.mjs --check`。
- **Diff**：新增 101 个纯 ZX 文件；更新 `modules.json`、`compiler/build/standard.zig`、`cli/build/cache_identity.zig`、`narrow_append.zx`、`imported/enter/enter.zx` 及 8 个现有 `float`/`encoding` `.zx`。
