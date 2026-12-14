# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w386-stage3/bin/zxc-bootstrap` (`12.72 MB`, `13,341,360 B`)
- **SHA-256**: `ce0e2b50417a1b702185c4f23e299cd6fa16b94959966c2ce23da5b90db455fc`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-390.md](waves/wave-390.md)：`S3b-2b` 完成应用级 `createRef`/`$ref.*` 编译器 `init`/`dispose` 合成、`genz` 运行时代码生成（`RefLock`/借用 `Refs`/懒初始化 `ensureRef_<i>`/逆序 `disposeRefs`/`ReadOnly` `<Parallel>`）与三端宿主 E2E，并抽取 9 处 `genz` `loop` 辅助函数回收体积（`smoke=8.13s/277MB/12.86MB`、`Tier 1 12/12`、`test-state-runtime` 20/20、`ownership=PASS`、`unref 0f/0e`）。

## Next Queue

1. **S3b-2c（`S3` 收口）**：完成局部标量原子 `useRef<T>(initial)` 编译器识别/改写、`genz` 栈上局部原子细胞代码生成与规则/测试验证，退役面向用户层的 `opaque`/`mutable_opaque`（保留内部宿主/边界机制），全部通过后勾选 [todos_self_hosted.md](../../todos_self_hosted.md) 中的 `[x] S3`。
2. **S2-rev（紧接 `S3`，早于 `S4/S5/S6`，严格分两波完成）**：
    - **第一波**：编译器支持 `export declare capability` Effect Module 直调（`import fs from "std:fs"` / 具名导入）、放开普通 ZX 辅助模块与 `if`/`loop` 内调用并向上传播 effect 行（`reducer`/`selector`/`updater`/私有纯函数仍硬拦截）、`<Provider>` 按 effect 行静态单态化，暂保留 `std` 现有 `use*` 双形态窗口，补齐正反例与 E2E 测试后 Tier 2 晋升 `stage0`。
    - **第二波**：基于新 `stage0` 全仓迁移 `cli`/`compiler`/`genz`/`test` 调用并从 `packages/std` 删除 `useFs`/`useHttp`/`useProcess`/`useEnv`/`useChildProcess`/`useClock`/`useRandom`/`useLogger`/`useBlake3`（保留 `std:random`、`std:log` 与 `useRequest`/`useSignal`/`useDeadline`），随后再次 Tier 2 晋升干净 `stage0`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 与修订后的直调规范依次推进。
