# Wave 157 验收档案

> 基线提交：`1e063ad11` · 阶段属性：**纯 Carbon 诊断整改波（`todos_diagnosis.md` 优先收口，不夹带 `todos_self_hosted.md` 删 Zig 任务）** · 验收档位：**Tier 1（增量 `stage1` + 冒烟 + `compiler` / `cli` 单测 + 全量 `test-standard-resources` + `test-gateway` + `test-application-json-gateway`）**
> 固定 `stage0` 引导器继续钉选 Wave 156 Tier 2 里程碑产物 `.zig-cache/verification-tmp/wave156-stage2/bin/zxc-bootstrap`（SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`）。

## 一、本波变更与三轨收口

1. **Track 1（`Stage 3A / S3-A2` — 生产级并发 HTTP Gateway，`packages/genz/src/analysis/gateway/**`, `packages/test/{build/gateway.zig,tests/runtime/gateway/**}`）**：
    - `gateway/host/`：接入 `std.Io.Semaphore`（4096 并发槽）+ `std.Io.Group.concurrent` 并发调度与共享 `application.State` 互斥保护；落地 `accept` 瞬态错误自愈（瞬态立即重试、FD/资源耗尽 10ms 退避）、4 段 POSIX Socket 硬超时（10s 首头 / 60s Keep-Alive 空闲 / 30s 读体 / 30s 写回）、Keep-Alive 连接复用（单连接最多 1000 请求）以及 32 MiB `LimitedAllocator` 单请求 OOM 隔离（零分配返回静态 `503 Service Unavailable` 不断服）。
    - `gateway/http/` & `gateway/invoke/response/`：落地 `8 KiB` 起步 `1.5×` 渐进 `remap` 读体（`read_progressive.zx` 等）防止 `Content-Length` 内存放大；响应输出增加编译期浮点可达性静态判定（`has_float.zx`），非浮点输出直走 `request.respondStreaming`（4 KiB 栈缓冲零 `gpa` 中转），含浮点输出走受限 `LimitedAllocator` 缓冲确保尾端 `Inf`/`NaN` 溢出仍原子返回 `500`；经核查 Zig `0.17.1` `std/http/Server.zig` `Head.parse` 不拒绝缺冒号/头名含空格/头值含 NUL，保留 `validHead` 以维持 RFC 9112 安全与既有 5 项畸形头回归测试。
    - `gateway/routing/` & `gateway/dispatch/`：落地编译期压缩 Radix Trie 静态路由（`routing/{model,lcp,subtree,trie,prefix,terminal,emit_node,emit}.zx`）与零拷贝 `path`/`raw_query` 拆分，保留 `?query` 查询串且 $O(\text{path\_len})$ 零分配匹配。
    - 回归测试：`packages/test/tests/runtime/gateway/{request,body,concurrency,run_test}.ts` 补齐 `transfer-encoding: chunked` 解码、Slowloris 并发压测、Keep-Alive 同连接复用与共享前缀 Radix Trie `?query` 路由测试。
2. **Track 2（`Stage 4C / S4-C1` — `std:http` & `std:child_process` 生产级升级，`packages/std/{src,interfaces}/{http,child_process}*`, `packages/test/tests/{standard/resources,runtime}/{http,child_process,child_input}/**`）**：
    - `std:http/transport.zig`：落地 `std.Once` 进程级只读 `RootCaBundle` 缓存与 64 槽空闲 `ConnectionPool`（默认 `keep_alive = true`，60s 空闲淘汰 + LRU 淘汰）。
    - `http.d.zx` & `std:http/{root,options,headers}.zig`：补齐 `TlsDisabled`/`Timeout`/`TooManyRedirects` 与可选 `timeout_ms`/`max_redirects`（跨域重定向自动剥离 `Authorization`/`Cookie`），响应头切换为 8 KiB 栈缓冲按需扩容。
    - `child_process.d.zx` & `std:child_process/{root,run}.zig`：补齐可选 `timeout_ms`（`SIGTERM -> 200ms -> SIGKILL` 升级终止与完整回收），确认 `batch.zig` 零私有 `page_allocator` GPA 并补充零泄漏/超时回归测试。
3. **Track 3（`Stage 4C / S4-C2` — `std:url`/`querystring`/`path`/`zlib`/`crypto` 零碎片升级，`packages/std/{src,interfaces}/{url,querystring,path,zlib,crypto}*`, `packages/test/{build.zig,tests/standard/resources/**}`）**：
    - `std:url` & `std:querystring`：落地 512B 栈缓冲构造 + 单缓冲 `pack()` `Url` 布局、`url.canParse` 零分配 `NoopSink` 校验（`parser/validate.zig`）、`search_params/sort.zig` 零分配 UTF-16 码元序比较与 `querystring/percent.decode` 无转义零拷贝快路径。
    - `std:path`、`std:zlib`/`zstd` & `std:crypto/blake3`：`path/resolve.zig` 落地 `[64][]const u8` 栈段数组 + 单次 `alloc` 拼装（新增 `path_resolve_test.zig` 并接入 `test-standard-resources`）；`zlib`/`zstd` 落地在线 `ChecksumWriter`（`Adler32`/`Crc32`/`XxHash64`）消除小帧固定窗口分配与二次扫描；`blake3.zig` + `crypto/blake3.d.zx` 落地动态 `stack_depth * 32` 状态快照与单趟 `blake3()`。
4. **仓库规则与执行护栏同步收口**：
    - 更新 `AGENTS.md`、`docs/todos_{diagnosis,self_hosted}.md`、`docs/user_request.log`、`scripts/{run_bounded,check_repo_rules,test_run_bounded,test_repo_rules}.py` 与 `skills/{swarm-orchestrator/SKILL.md,codex-executor/scripts/{audit_wave,relay_goal_session}.py}`：固化“先全量完成 `todos_diagnosis.md` 再启动 `todos_self_hosted.md`”、`audit_wave.py --diagnosis-gate` 分阶段门禁、禁止 `todos_*.md` 记录波次流水账、禁止 worktree 与子 agent 运行 `zig build`、全局 `flock` 编译串行锁与 12 GB RSS 看门狗，以及“用户提问先中文回复再执行”约定。

## 二、门禁审计与统计

- `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`：`AUDIT=PASS POW=EXEMPT(diagnosis) GATE=diagnosis BASE=HEAD FILES_ZIG=19`
    - **总 Zig 净删行（本波为标准库诊断增强）**：`+1,554`（`+1,784 / -230`，全部位于平台白名单 `packages/std/src/**`）
    - **单文件最大 Zig 净增**：`+357`（`packages/std/src/http/root.zig`，诊断期 `--diagnosis-gate` 豁免自举 `+50` 上限）
    - **seed Zig 净变**：`+0`
    - **有效 RX/ZX 净变化**：`+2,779`（有效 `+2,932 / -153`，原始 `+4,567 / -399`，新增 `28` 文件，`unref=0`，`micro_wrap=0`）
    - **防退化边界**：`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`
- `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`
- 工具链脚本单测：`test_run_bounded.py`（`9/9` PASS）、`test_repo_rules.py`（`19/19` PASS）
- `.rx` / `.zx` 格式与检查：`zxc fmt --check` & `zxc lint` `59/59` 全过（`FAIL=0`）

## 三、构建与回归验收

- 增量 `wave157-stage1` 构建（from `wave156-stage2`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：PASS
- `scripts/smoke_stage1.py`（`wave157-stage1`）：`STAGE1_SMOKE=PASS`（`11.1s`，`infer 3741ms / emit 4678ms / write 225ms`）
- `packages/compiler`（`zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4`）：PASS（`371/371`）
- `packages/cli`（`zig build` & `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：PASS
- `packages/test` `test-standard-resources`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：PASS（`278/278` 步，含 3,000+ 单元测试、`std:http` 70 项应用测试、50 项 stdio 测试、`child_process`/`child_input`/`url`/`querystring`/`path_resolve`/`zlib`/`crypto`）
- `packages/test` `test-gateway`（`89/89` 项，含并发 Slowloris、Keep-Alive 复用、Radix Trie `?query`）& `test-application-json-gateway`（`52/52` 项）：PASS
