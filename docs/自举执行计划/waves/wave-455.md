# Wave 455: CB-1d CLI `--backend` 开关、`x86_64` debug `-fno-llvm` 与自托管探针

**结论**：完成 `[x] CB-1d`（同步收口 `[x] CB-1`）：为 `zxc build` 新增 `--backend=llvm|self-hosted` 显式开关并在原生 `x86_64` `--optimize debug`（宿主链接器可用且非 `--host node`/`wasm`）下自动开放 `-fno-llvm` 快速路径；新增 `scripts/probe_zig_self_hosted.py` 3 项探针与单测，实证当前 `aarch64-macos` Zig `0.17.1` 自托管仍不具备解锁条件（`UNLOCK_AARCH64_FNO_LLVM=no`）。

- **Smoke**: 沿用固定基线 `w454-stage3`（`12.79 MB`, `wall=10.04s`, `max_rss=334MB`；未改 `compiler`/`genz` 生成器）
- **Probe**: `aarch64-macos` Zig `0.17.1` 三项实测：`main_exe` 触发 `OOM_GUARD`（`2634.2 MB > 2048 MB`, `exit=137`）、`vector_reduce` 报 `CallAbiIterator.param(@Vector(16, u8))`（`exit=1`）、`std_hash` PASS（`0.072s`）；`SELF_HOSTED_PROBE=FAIL`, `UNLOCK_AARCH64_FNO_LLVM=no`
- **Verify**: `packages/cli` 构建（`zxc build --help` 校验 `--backend`）、`zxc format --check` & `zxc lint`（13 个改动 `.zx`/`.rx` 全过）、`packages/test`（`test-backend-publish` 含 13 组 `--backend`/目标判定场景 + `test-standard-cli` + `test-rx-cli` + `test-semantic-lint`，`194/194` JS + Zig 全过）、`pnpm run test:rules 49/49`、`REPO_RULES=PASS`、`AUDIT=PASS`

## 核心改动

- **CLI `--backend` 参数与原生 `x86_64` debug 快速路径（`packages/cli/src/**`）**：在 `arguments/` 增补 `--backend`（`llvm`/`self-hosted`）解析、重复选项检查及 `--mode lib` 互斥报错；经 `backend/{host.d.zx,model.zx,active.rx,command.rx}`、`native.zig` 与 `command/prefix/{model.zx,start.zx}` 汇入 `no_llvm_flag` 判定，默认维持 `aarch64` 与交叉编译走 LLVM。
- **Zig `-fno-llvm` 兼容探针与测试（`scripts/probe_zig_self_hosted.py`, `scripts/test_probe_zig_self_hosted.py`, `packages/test/**`）**：基于 `run_bounded.py --timeout 15 --max-rss-mb 2048` 隔离校验 `main_exe`/`vector_reduce`/`std_hash` 并输出 JSON/文本裁决；补齐 4 项 Python 单测与 `backend_publish/command_test.zig` 13 项命令生成断言，同步纳入工作区新增的 `EU-1..4` 方案文档与周期健康报告更新。
- **Diff**: 19 modified + 4 new（`command_test.zig`, `probe_zig_self_hosted.py`, `test_probe_zig_self_hosted.py`, `zx_entry_and_manifest_unification_plan.md`）+ 1 rotated perf HTML，零 `--serve` 或 worktree 残留。
