# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w386-stage3/bin/zxc-bootstrap` (`12.72 MB`, `13,341,360 B`)
- **SHA-256**: `ce0e2b50417a1b702185c4f23e299cd6fa16b94959966c2ce23da5b90db455fc`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-389.md](waves/wave-389.md)：S3b-2a 完成应用级 `useRef` 解析/降级、`dispose` 推导与 `sync` 并发放行、`<State>`/`<Parallel>` 安全校验及 `use_ref_test.zig`（`smoke=8.21s/277MB`、`Tier 1 12/12`、`test-state` 82/82、`test-state-runtime` 17/17、`unref 0f/0e`），并随波提交方案 A 5 份修订文档。

## Next Queue

1. **S3b-2b（`S3` 收口）**：完成 `genz`/Zig 后端 `$ref.*` 运行时代码生成（`once` 惰性初始化、退出按获取逆序调用 `dispose`、宿主注入 `borrowed` ref）、局部标量原子 `useRef<T>(initial)`（含 E2E 运行时测试），并退役用户层 `opaque`/`mutable_opaque` 后勾选 `[x] S3`。
2. **S2-rev（紧接 `S3`，早于 `S4/S5/S6`，严格分两波完成）**：
    - **第一波**：编译器支持 `export declare capability` Effect Module 直调（`import fs from "std:fs"` / 具名导入）、放开普通 ZX 辅助模块与 `if`/`loop` 内调用并向上传播 effect 行（`reducer`/`selector`/`updater`/私有纯函数仍硬拦截）、`<Provider>` 按 effect 行静态单态化，暂保留 `std` 现有 `use*` 双形态窗口，补齐正反例与 E2E 测试后 Tier 2 晋升 `stage0`。
    - **第二波**：基于新 `stage0` 全仓迁移 `cli`/`compiler`/`genz`/`test` 调用并从 `packages/std` 删除 `useFs`/`useHttp`/`useProcess`/`useEnv`/`useChildProcess`/`useClock`/`useRandom`/`useLogger`/`useBlake3`（保留 `std:random`、`std:log` 与 `useRequest`/`useSignal`/`useDeadline`），随后再次 Tier 2 晋升干净 `stage0`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 与修订后的直调规范依次推进。
