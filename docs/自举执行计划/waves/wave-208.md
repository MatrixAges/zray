# Wave 208：`compiler` 后端签名与常规调用自举（`SH4-H`/`SH3-A`）、死包装清退与 `cli` Store/Lint/Watch/Publication 迁出（`SH5-E`–`SH5-I`）

> 基线：`b34f2b8b4` · 固定 `stage0`：**`.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap`**（`12.47 MB`，SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`）· 零新增四类越界、零 `RawCode`、`@ptrCast` `+0`、`op_switch` `-1`、`SEED_NET` `+0`、`unref=0`、`micro_wrap=0`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波核心改动

1. **`compiler` 后端签名选配、常规调用规划与词法/分析死文件清退（`SH4-H` / `SH3-A` / `core`）**：
    - 新增 [signature_plan](../../../packages/compiler/src/backends/zig/signature_plan/select.zx)（6 份 `.zx`）与 [regular_calls](../../../packages/compiler/src/backends/zig/regular_calls/prepare.zx)（`model`/`last_quote`/`scan_one`/`scan_slice`/`scan_column`/`prepare`/`scan`），经 `LibrarySignatureSelect`、`LibrarySignatureAssemble`、`RegularCallsPrepare` 与 `RegularCallsScan` 替换 [library.zig](../../../packages/compiler/src/backends/zig/library.zig) 签名 BFS/拼接及 [modules.zig](../../../packages/compiler/src/backends/zig/modules.zig)（`-154L`）常规调用分组与扫描，并 `git rm` `regular_calls/{build.zx,index.rx,select.zx}`；
    - 物理 `git rm` [lexer.zig](../../../packages/compiler/build/lexer.zig)（`-13L`）、[binding_path.zig](../../../packages/compiler/src/zx/analysis/binding_path.zig)（`-56L`）、[types/view.zig](../../../packages/compiler/src/zx/analysis/types/view.zig)（`-15L`）、[lex.zig](../../../packages/compiler/src/zx/frontend/lex.zig)（`-44L`）及 `decode.rx` / `{unwrap,wrap}_syntax_selection.zx`，将测试词法适配收口至 `packages/test`（`tests/support/lexer.zig`、`build/lexer.zig`），并清理 `core/{syntax,columns,symbol_table}` 及 `compiler/{root,library/root,backends/zig/modules}` 无调用 `pub fn`。
2. **`cli` 包 Store 校验戳、批量 Lint、事件监视、目录观察与原生宿主迁出（`SH5-E`–`SH5-I`）**：
    - 包缓存戳迁入纯 RX/ZX [store/cache/stamp](../../../packages/cli/src/package/store/cache/stamp/check.rx)（`std:fs` + `std:crypto/blake3` + `chmod`），移除 `package/store.zig` `-165L` 与 `.d.zx` 2 项原生声明；
    - 新增 [lint/batch/collect.rx](../../../packages/cli/src/cli/lint/batch/collect.rx)（6 份 `.rx`/`.zx`）与 [watch/driver/watch_paths.zx](../../../packages/cli/src/cli/watch/driver/watch_paths.zx)，消除 `cli/lint/batch.zig` `-113L` 遍历与 `cli/watch/events.zig` `-65L` 重复路径哈希/双循环；
    - 以 `std:fs`（`readdirMetadata`/`stat`/`lstat`/`readFile`）与 `std:crypto` 替换 `watch/observation/read.zig` `.List`/`.Digest`/`.BoundedText`/`.Access`（`-77L`，保留 `.BoundedDigest` inode/perms 检查；`git rm content_request.zx`），移除 `publication/directory.zig` probe 路径（经 `stat_probe.zx` 统一，`-20L`），迁出 `cli/rx/load.zig` `canReuseRootProject`/`pathWithinDir`（`reuse_root.zx`，`-28L`）、`cli/native_sources.zig` Zig 字面量解码（`literal.zx`/`decode_escape.zx`，`-24L`）、`main.zig` 用法常量与死 `Snapshot.find`。

## 2. 工作量证明（`audit_wave.py --wave-gate`）

- `AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=30`
- **总 Zig 净删行**：`PROD_ZIG: +188 -1196 NET=-1008`（`RATIO=0.1572`、`DEL_FILES=4`：`packages/compiler/build/lexer.zig`、`packages/compiler/src/zx/analysis/binding_path.zig`、`packages/compiler/src/zx/analysis/types/view.zig`、`packages/compiler/src/zx/frontend/lex.zig`）
- **单文件最大 Zig 净增**：`+6 (packages/cli/build/standard.zig)`（`CAP<=50`）
- **seed Zig 净变**：`SEED_NET: +0`
- **有效 RX/ZX**：`EFF_RX_ZX: +705 (eff +900/-195, raw +1347/-494 net +853, new_files=12, unref=0, micro_wrap=0)`
- **合规**：`ptrCast=+0(+0/-0)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=-1(+0/-1)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 3. 实测验证（Tier 1）

1. **Track 1 试点 `w208-pilot-stage1` 增量引导构建与冷冒烟**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w204-stage2`）：
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w208-pilot-stage1/bin/zxc-bootstrap`：**`wall=5.87s max_rss=244MB bin=12.38MB STAGE1_SMOKE=PASS`**。
2. **编译器与 CLI 构建及命令行冒烟**（均在终版源码后执行通过）：
    - `packages/compiler`：`zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w204-stage2/bin/zxc-bootstrap test`（12s，exit 0）；
    - `packages/cli`：`zig build` + `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w208-pilot-stage1/bin/zxc-bootstrap`（54s，exit 0）；`zxc --help` 与目录 `zxc lint` 冒烟通过。
3. **`packages/test` 定向回归验证**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w208-pilot-stage1`）：
    - Batch A（包与发布）：`test-package-store`、`test-package-archive`、`test-package-manifest`、`test-native-packages`（4/4）均通过（`test-backend-publish` 含 `355fb9d00` 遗留 `observed.zig`、`test-toolchain` 含 L56–58 既有基线路径错位且 `embedded index` 与 `cold cache` 均通过）；
    - Batch B & C（CLI / Watch / Store / ABI / Compiler）：`test-watch-recovery`、`test-rx-watch`、`test-rx-cli`（11/11）、`test-rx-project-cli`（16/16）、`test-loop-string-copy`、`test-rx-inference`、`test-midend-opt`、`test-ownership-contracts`、`test-watch-library`（1/1）、`test-native-aliases`（10/10）、`test-rx-store-paths`（16/16）、`test-rx-state-app`（8/8）、`test-native-generation`（1/1）全部通过（4 项编译器旧夹具 `test-{scanner-metadata,expression-preparation,template-preparation,type-parser}` 为 `355fb9d00` CanonicalStruct ABI 改动后遗留基线编译失败）。
4. **规则检查**：
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve --verbose`（`AUDIT=PASS POW=PASS`）
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）
