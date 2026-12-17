# Wave 497: 运行时错误返回零拷贝帧改写、IDNA 静态表紧凑化与 Tier 2 `stage0` 晋升

**结论**：对照 [plan-497.md](../plans/plan-497.md) 在 `genz` 打印器侧以零拷贝 `O(1)` token 帧改写消除 `Error!BigStruct` 错误返回生成的纯零 `__TEXT.__const` 膨胀，并完成 `std:url` Unicode 18.0.0 IDNA/NFC 静态表 6-bit Base64 紧凑化，将 `zxc-bootstrap` 从 `12.97 MB` 降至 **`12.05 MB`**（净收回 **~`942 KB`** 余量）且达成三阶段位级不动点并晋升新 `stage0`。

- **Plan & Metrics**: [plan-497.md](../plans/plan-497.md) · `GATE=diagnosis (AUDIT=PASS)` · `STAGE3_FIXED_POINT=0a26c19adb058529858f9e10100e8d48c29a8917143cb8185cd6c735d99aac4d` · `bin=12.05MB (12,639,152 B)` · `wall=11.34s` · `max_rss=334MB` · `__TEXT.__const: 1,499,632 B -> 663,104 B (-836.5 KB)` · `__text: 11,603,452 B -> 11,516,688 B (-86.8 KB)` · `bundle.z: ~137 KB -> 119,721 B`

## 工作量证明与按模块验证

- **`genz/src/printer` 零拷贝错误返回块发射（`M1''`）**：`statement/value.zx` 与 `expression/control.zx` 对 `ExpressionsKind.ErrorValue` 返回值直接转交 `error_return_frames.zx` 组装结构化局部错误块（不复制 `Ast`、`<= 146` 行），彻底消除 LLVM `-Osmall` 下每组 `Error!BigStruct` 生成的 40 KB 全零只读常量与 `memcpy`；通过 `compiler` `zig build test`、`w497-stage2 == w497-stage3` 三阶段自编译位级一致验证，以及新版 `stage0` 重编 `cli` 后定向通过 `test-standard-json`、`test-standard-cli`、`test-url-idna`、`test-url-api`。
- **`std:url` IDNA/NFC 静态表 6-bit Base64 紧凑化（`M3`）**：完整保留 `license.txt` 与全部 25,557 条 Unicode 18.0.0 记录，将 `idna/data/` 27 个分片合并为 7 个无损单表 `.zx`（删 20 个分片）并在 `idna/tables/` 新增零堆分配 `b64.zx`（移除 `hex.zx`）；通过 `test-url-idna`（6,396 条）、`test-url-nfc`（20,171 + 293,187 校验 + OOM）、`test-url-host`、`test-url-api`、`test-url-api-library` 与 `test-url-api-native`（各 6,193 条）。
- **基线晋升与合规检查（`M4`）**：固定 `w497-stage3` 至 `.zig-cache/.cleanup-keep` 并清理临时目录；`zxc format --check`、`zxc lint`、`unref == 0`、`audit_wave.py --diagnosis-gate`（`AUDIT=PASS`）、`check_repo_rules.py`（`REPO_RULES=PASS`）与 `npm run test:rules` 全过。
