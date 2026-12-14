# Wave 411 (`H-barrel-3a`)

**结论**：试点并扩面清零 `packages/compiler/src` 下所有纯净无遮蔽、无互环且单 host 边界的目录，新增 **171 个 barrel**（改写 1,300+ 消费文件），使 `compiler prefer-barrel-import` 从 `960` 降至 `300`（`-660`）、`cli prefer-barrel-import` 降至 `4`（`-2`），且 `w411-stage1` 体积与 `Segment __TEXT` 均明显回落（降 `5,728 B`，余量升至 `18,453 B`）。

- **Stage1 & Verify**：试点 `w411-pilot-stage1`（3 桶：`lexer`/`expressions/state`/`modules/path`）`Segment __TEXT=13,405,931 B`、`smoke_stage1.py` `wall=8.84s max_rss=279MB`；全量 `w411-stage1` `BIN=13,604,000 B`（`12.97 MB`，`Segment __TEXT=13,400,043 B < 13,418,496 B`，较 `w410-stage1` 降 `5,728 B`）、`smoke_stage1.py` `wall=9.71s max_rss=281MB`（`STAGE1_SMOKE=PASS`）；4-manifest `--partitions 4` `ZXC_CHECK_OWNERSHIP=1 total=0`；`TIER1_VERIFY=PASS (12/12, 245.5s)`、`test-shortcut-lint` + `test-semantic-lint` 全绿；7 包 `zxc lint --no-comments` 零错误（`compiler prefer-barrel-import 960 -> 300`、`no-barrel-bypass = 33`、`cli prefer-barrel-import 6 -> 4`、`genz = 0`、`.zx barrel-explicit-index = 0`）；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **`cli/build/source.zig` VFS 目录拷贝对齐**：将 `zx/modules/path` 与 `zx/modules/project/target/scope` 的单文件枚举改用 `addCopyDirectory` 挂载至 `compiler_rules/*`，并保持 `pkgs` `compiler_path/resolve` 前缀导入兼容；暂延 2 个部分拷贝目录（`inputs/file_versions`、`zx/modules/compiled`）与 `inputs/snapshot` 等至 `H-barrel-3b`。
2. **`171` 个纯净 `compiler` 目录建桶**：覆盖 `zx/frontend/lexer`、`zx/frontend/parser/expressions/state`、`rx/analysis/inference/graph`、`zx/ownership/runtime/work`、`zx/analysis/semantic/resolving`、`zx/modules/path`、`backends/hardware/*` 等 171 目录（经全量 Tarjan SCC=0 与 host/.d.zx 边界核验），留余 ~70 目录（14 互环组、21 遮蔽、28 单目录环、1 混合 host 与 6 部分拷贝目录）归入 `H-barrel-3b`。

- **Diff**：`PROD_ZIG +2 -7 (net -5, cli/build/source.zig)`，`EFF_RX_ZX +51 (eff +561/-510, raw +4528/-4203, new_files=171, SEED_NET=0)`，`packages/ 1692 files changed, 3361 insertions(+), 4210 deletions(-)`。
