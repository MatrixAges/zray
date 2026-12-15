# Wave 425 (`S4b-2`: Positional `useMemo` with Auto-Inferred Deps & 1M Bounded-LRU Benchmark)

**结论**：完成 `S4b-2` 暨 `S4` 阶段收官——实现位置隔离局部记忆化 `useMemo(() => ...)`（自动推断外部可比依赖、单条目零拷贝命中与类型标注支持）及 `{ key, capacity }` 有界 Map-LRU 记忆化（支持不可比工厂输入、MRU 保活、`<Call fn>`/`<Call module>` 隔离与 `<Transaction>` 回滚），并通过百万次有界 LRU 淘汰 RSS 平台压测，正式勾选 `[x] S4`。

- **Stage1 & Verify**：`w425-stage1`（`-Doptimize=ReleaseSmall`）`BIN=13,078,688 B`（`12.47 MB` <= `13,631,488 B`），`Segment __TEXT=12,865,079 B`；`smoke_stage1.py` `wall=10.30s max_rss=284MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；`test-state` `104/104`（0 泄漏；`[S4b 1M LRU bench]` `live_100k=78,068 live_500k=78,068 live_1m=84,100 rss_100k=3,194,880 rss_500k=3,194,880 rss_1m=3,194,880 evac=142,855`）、`test-state-runtime` `26/26`、`test-rx-state-app` `8/8`、`test:rules` `44/44`；`TIER1_VERIFY=PASS (12/12, 381.4s)`、`format:check` `exit=0`、`REPO_RULES=PASS`、`AUDIT=PASS (unref_repo=0f/0e)`。

## 核心改动

1. **`useMemo` 识别、选项复用与自动依赖推断（`packages/compiler/src/rx/analysis/state_hooks/`、`project/mixed/{zx,state_hooks}.zig`）**：全链路打通 `use_memo_names` 识别与降级符号过滤，共用 `parse_local_options.zx` 解析 `{ key, capacity }`；新增 `extract_use_memo.zx` 与工作栈依赖遍历器 `extract_memo_deps.zx` / `memo_deps_field.zx` / `memo_deps_stmt.zx`（追踪函数输入 `in` 与前置绑定、处理 lambda/`StateBlock`/分支遮蔽并剥离内置属性、防可选窄化深字段提升）。
2. **AST 降级、纯度与类型探针及零值初始化（`ast_lower/`、`local_states.zig`）**：新增 `memo_stmt.zx` / `memo_unkeyed.zx` / `memo_unkeyed_deps.zx` 与共享 `typed_const.zx`，为无键 `useMemo` 生成前置依赖校验与 `{ entry: { d0.., value } }` 缓存写入、为有键 `useMemo` 生成 LRU `mruTouch` 与失配 `__zx_lru_upsert`；在 `local_probe.zx` 与 `local_states.zig` 探测依赖与值类型，硬拦截有副作用/capability 工厂与不可比无键依赖并构建结构化 `{ entry: null }` 初始程序。
3. **百万次压测、全量单测/E2E 与里程碑收口（`packages/test/tests/state/`、`docs/todos_self_hosted.md`）**：在 `local_state_hooks_test.zig` 与 `runtime_e2e_test.ts` 覆盖 0/1/多/链式自动依赖、堆/可选返回值、有键非可比输入 LRU、`<Call module>` 隔离、`<Transaction>` 回滚、全套负例诊断与 10⁶ 次有界 LRU 淘汰 RSS 平台压测，验收通过后勾选 `[x] S4`。

- **Diff**：`PROD_ZIG +182 -6 NET=+176 (SEED_NET=+0)`，`EFF_RX_ZX +972 (eff +1134/-162, raw +1653/-225 net +1428, new_files=9, unref_repo=0f/0e)`。
