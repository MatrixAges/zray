# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w386-stage3/bin/zxc-bootstrap` (`12.72 MB`, `13,341,360 B`)
- **SHA-256**: `ce0e2b50417a1b702185c4f23e299cd6fa16b94959966c2ce23da5b90db455fc`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-387.md](waves/wave-387.md)：S3a 完成 `export declare ref` 解析、`dispose` 语义校验、`owned` 构造输出放行（含 IR 校验）及 `createState`/`createAdapter` 禁存 `ref` 门禁（`smoke=8.14–8.56s/276MB`、`Tier 1 12/12`、`test-state`/`test-state-runtime`/`test-native-*` 全过、`ownership total=0`）。

## Next Queue

1. **S3b 收口**：实现 `createRef` / `useRef`（`.state.zx` 解析与初始化、`once` 并发安全创建、应用退出按获取逆序调用 `dispose`、同模块/跨模块禁止多写或静态可判定双写隔离）及宿主注入 `borrowed` ref，并退役非 `std` 的 `opaque` / `mutable_opaque` 关键字，验收后勾选 `[x] S3`。
2. **S4 推进**：在三纪元回收基础上按 slice 独立记账疏散，并实现位置局部状态 `useState(initial)` / `useReducer` / `useMemo`。
