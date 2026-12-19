# Plan 529 — Retire Zig `std:path` (`-2,723L`, 7 files) & Promote 3-Stage Fixed-Point `w529-stage3`

## 目标与门禁

- 门禁：`--diagnosis-gate`（Tier 2 三阶段不动点晋升 + 物理删除已完全被纯 ZX 替换的 `std:path` Zig 实现）
- 上游基线：`12581f9e5`（`packages/compiler/zig-out/bin/zxc-bootstrap`，`12.47 MB`，已内嵌纯 ZX `std:path`）
- 严禁放宽任何测试断言或 `smoke_stage1.py` 红线（`1200MB / 12.00s / 13.00MB`）。

## 任务清单

- [x] 快照 `12581f9e5` 构建产物为 `.zig-cache/verification-tmp/w529-stage1/bin/zxc-bootstrap`
- [x] 物理删除 `packages/std/interfaces/path.d.zx` 与 7 个 `packages/std/src/path/**/*.zig`（`-2,723L`）
- [x] 清理 `packages/std/src/root.zig`、`packages/compiler/build/standard_types.zig`、`packages/cli/build/standard.zig` 的 Zig `path` 绑定，在 `packages/cli/build/cache_identity.zig` 加入 `std/src/path`
- [x] 新增 `packages/test/build/path_zx_impl.zig` 与 `packages/test/tests/standard/resources/path/{zx_path_bridge.zx,compile_zx_path.zig,test_standard.zig,zx_impl.zig}`，保持全部断言与 OOM 检查不变并将 `test-standard-path` 切至纯 ZX `std:path`
- [x] 完成三阶段自编译 `w529-stage1 -> w529-stage2 == w529-stage3`（逐比特 SHA-256 一致），清理 `stage1`/`stage2` 并更新 `.zig-cache/.cleanup-keep`
- [x] 以 `w529-stage3` 重建并验证 `compiler`（`bootstrap-stage test`）、`pkgs`、`cli`、`test-standard-path`、`test-standard-runtime -j1`、`test-zlib`、`test-toolchain`、`test-library-publish`、`test-standard-cli`、`test-standard-json-app`、`test-standard-compress-app`、`test-standard-regex-app`、`test-genz-mem-lowering`
- [x] 通过 `format.mjs --check`、`REPO_RULES=PASS`、`--report-unreferenced --workspace --fail-on-findings`（`manifests=7 files=0 exports=0`）及 3 轮隔离 `smoke_stage1.py`
- [x] 更新 `wave-529.md`、`HANDOFF.md`、`todos_self_hosted.md`（无波次号），`git add -A`，通过 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`，英文 `feat(...)` 提交并推送
