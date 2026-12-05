# Wave 158 验收档案

> 基线提交：`00a54dcb1` · 阶段属性：**纯 Carbon 诊断整改波（`todos_diagnosis.md` 优先收口，零提前自举删 Zig）** · 验收档位：**Tier 1（增量 `stage1` + 冒烟 + Store 全套 / Gateway / Archive / Pkgs / Library / Standard 资源 + `compiler` / `cli` 单测 + 真实 CLI 端到端冒烟）**
> 固定 `stage0` 引导器继续钉选 Wave 156 Tier 2 里程碑产物 `.zig-cache/verification-tmp/wave156-stage2/bin/zxc-bootstrap`（SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`）。

## 一、本波变更与三轨收口

1. **Track 1（`Stage 3A / S3-A1` — `<Store>` 三纪元无锁快照与双缓冲 $O(\text{Live})$ 压缩，`packages/core/src/memory/arena.zig`, `packages/genz/src/analysis/{access,expressions/evaluate,store,gateway}/{adapter,host}/**`, `packages/compiler/src/backends/zig/{modules,library}.zig`, `packages/test/tests/rx/runtime/store/**`）**：
    - `core/memory/arena.zig`：`zx.Arena` 新增 `[min_addr, max_addr)` 区间包围盒（含 `recordChunk` 与 `recomputeBounds` 在 `rewind`/`reset` 维护边界）提供 $O(1)$ `contains` 快速拒绝；配合请求期无条件 `request.deinit()` 释放，`test-arena` 全部通过。
    - `genz/analysis/store/{epoch,adapter,claim,lifecycle,regions,request,state,storage}`：生成 3 纪元 `ReaderSlot`（`MAX_READER_SLOTS = 128`）原子发布/读取与双缓冲 `evacuate` 疏散压缩；新增 `store/epoch/{needs_promotion,promote,promote_fields,promote_slice,reader,prepare,publish,evacuate,commit_helper,rekey_claim,rekey_loops}.zx`（通过 `@typeInfo` 检查与推进增量 `promote`、菱形共享 `PtrForwardMap` 与零堆分配 `updateClaimSlot` 重键）；新增 `store/claim/slot_pointer.zx` 与 `store/adapter/read_slot.zx` 实现跨嵌套 `<Call module="..." />` 槽位转发（`zxReadStoreSlot`）；将 `reader.zx` 首初始化及宿主提交盒统一改由 `self.arena.allocator()` 分配以消除只读/OOM 路径内存泄漏；并在 `gateway/adapter/commit.zx` 同步已提交槽位以支持同服务多次连续 `<Call>` 提交。
    - `backends/zig/modules.zig`：移除 `frontend.storesOwnValues` 回收禁用门控（改为 `independent = true`），并更新 `tests/rx/runtime/store/{memory,io}/` 测试在 `request.deinit()` 生命周期语义下验证持久连续性与并发安全。完成 **Stage 3A 与 Stage 3 全部 `[x]`**，正式解锁 **Stage 4B**。
2. **Track 2（`Stage 4C / S4-C3` 前半 — 标准库纯值新模块，`packages/std/{modules.json,interfaces,src}/**`, `packages/test/tests/standard/resources/{crypto,math,string,time,fs/*}_test.zig`）**：
    - 新增 `std:time`（`monotonicNs(io): u64`、`nowUnixNs(io): i64` 适配 ZX 标量整型、`sleepMs(io, ms: u64)`）与 `std:math`（`sqrt`/`abs`/`floor`/`ceil`/`round`/`min`/`max`/`ln`/`exp`/`pow`/`sin`/`cos`）。
    - 扩展 `std:crypto`（`randomBytes(allocator, io, length)`、`randomUuidV4(allocator, io)`）、`std:string`（零拷贝 `trim`/`trimStart`/`trimEnd`/`startsWith`/`endsWith`/`indexOf` 与 `split`/`lines`）以及 `std:fs`（`readRange`/`chmod`/`mkdtemp`/`readdirMetadataBytes`），并接入 `packages/test/tests/standard/resources/` 回归及 `test-standard-resources`（`std:json` 保留待 `S4-A1` 递归类型完成后实施）。
3. **Track 3（`Stage 4D / S4-D2` — `pkgs` 菱形依赖合一与图校验线性化，`packages/pkgs/**`, `packages/cli/src/package/**`, `packages/test/tests/package_{archive,install}/**`）**：
    - `pkgs/src/version/` & `pkgs/src/registry/` & `cli/src/package/install/fresh/`：落地 `ActiveTrack`（`parse_track`/`same_track`/`compat_track`/`select_constrained`/`highest_constrained`/`check_track`/`commit_track`/`closure`/`reset_closure`）支持同主版本区间求交合一与约束冲突回溯。
    - `pkgs/src/graph/{walk,walk_flat}.zx`：消除 `.splice` 改为原地尾交换/数组写入线性化遍历。
    - `cli/src/package/{archive/extract,store/cache,store.zig}`：落地 `admit_path` + `seen.store.rx` 小写路径索引碰撞拒绝、`writeVerifiedStamp`/`hasVerifiedStamp` `.verified_sha256` 只读指纹印记缓存；恢复 `package_store.archive.extract`（复用 `cli_source.unpack_receipt` + SHA-256 校验与 `.alloc_always` 解析）修复 `test-package-archive` 编译与 OOM 泄漏测试，并跟踪 `fixtures/case_collision.tgz`。

## 二、门禁审计与统计

- `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`：`AUDIT=PASS POW=EXEMPT(diagnosis) GATE=diagnosis BASE=HEAD FILES_ZIG=15`
    - **总 Zig 净删行（本波为诊断期三纪元运行时与标准库扩展）**：`+567`（`+575 / -8`，含新增 `packages/std/src/{time,math,crypto/random}.zig` 与恢复 `package_store.archive`）
    - **单文件最大 Zig 净增**：`+216`（`packages/cli/src/package/store.zig`，诊断期 `--diagnosis-gate` 豁免自举 `+50` 上限）
    - **seed Zig 净变**：`+0`
    - **有效 RX/ZX 净变化**：`+1,258`（有效 `+1,643 / -385`，原始 `+2,572 / -492` 净 `+2,080`，新增 `14` 文件，`unref=0`，`micro_wrap=0`）
    - **防退化边界**：`ptrCast=+3(+3/-0)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`
- `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`
- `.rx` / `.zx` 检查：96 个改动/新增 `.rx`/`.zx` 文件 `zxc fmt --check` `0` 失败；`packages/pkgs` / `packages/cli` / `packages/std` 及非 AST 构建器 `.rx`/`.zx` `zxc lint` `0` 失败（仅 `packages/genz/src/analysis/store/{epoch/**,storage/shared.zx}` 12 个内部 AST 构造文件超默认 240 行软提示）。

## 三、构建与回归验收

- 增量 `wave158-stage1` 构建（from `wave156-stage2`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：PASS（`5009 modules analyzed, 4 generated, 3728 reused`）
- `scripts/smoke_stage1.py --timeout 30`（`wave158-stage1`）：`STAGE1_SMOKE=PASS`（`elapsed=10.2s`）
- Store / Gateway / Arena 套件：
    - `test-rx-store-runtime`（`-j2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：`65/65` 步 PASS（含 `test-rx-memory-state`、`test-rx-store-io`、`stores/loop/{batch,request,sparse}_test`）
    - `test-rx-state-app`（`8/8`）& `test-gateway`（`90/90` 项，含并发 GET 读快照与 POST 写提交）：PASS
    - `test-arena`（`-Doptimize=ReleaseSafe -Dgenerated-partitions=4`）：`12/12` 步、`3/3` 测试 PASS
- Package / Library / Standard 套件（`-j2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：
    - `test-package-manifest` & `test-package-install`（`init` 27/27、`install` 9/9 含菱形合一与回溯、`integrity` 2/2、`scopes` 6/6）：PASS
    - `test-package-archive`（`content`/`structure`/`paths` 含全分配失败注入与 `case_collision.tgz` + `generate_package_archives.ts --check`）：PASS
    - Batch A（`test-package-index` 64/64、`test-package-store`、`test-package-lock-graphs`、`test-package-lock-parsing`）：`82/82` 步、`84/84` 测试 PASS
    - Batch B（`test-package-archive`、`test-package-install-watch` 1/1、`test-package-http` 17/17、`test-native-packages` 4/4、`test-native-aliases` 10/10）：`79/79` 步 PASS
    - Batch C（`test-library-link`、`test-library-codec`、`test-standard-resources`）：`312/312` 步、`2908/2908` 测试 PASS（含 HTTP 70 项与标准流 50 项）
- 包级构建与单测（from `wave156-stage2`）：
    - `packages/compiler` `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4`：`28/28` 步、`371/371` 测试 PASS
    - `packages/pkgs` `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4`：`7/7` 步 PASS
    - `packages/cli` `zig build test`（`99/99` 步、`35/35` 测试 PASS）& `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4`（`69/69` 步 PASS）
- CLI 端到端冒烟：使用新编 `./packages/cli/zig-out/bin/zxc` 编译并执行混合 RX/ZX 应用（调用 `std:math`、`std:string`、`std:crypto`、`std:time`、`std:fs` 新增接口），返回预期 JSON 并退出 `0`。
