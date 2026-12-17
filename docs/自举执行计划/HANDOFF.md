# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w497-stage3/bin/zxc-bootstrap` (`12.05 MB`, `12,639,152 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `0a26c19adb058529858f9e10100e8d48c29a8917143cb8185cd6c735d99aac4d`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 派发）；遵循先做计划再执行、生产 `.rx`/`.zx` 新增 `>= 3,000` 行提交与仅测改动相关模块原则。

## Latest Completed Wave

- [wave-497.md](waves/wave-497.md)：对照 [plan-497.md](plans/plan-497.md) 在 `genz` 打印器实现零拷贝错误返回块帧发射（`__TEXT.__const` `1,499,632 B -> 663,104 B`，`__text` `-86.8 KB`）并完成 `std:url` IDNA/NFC 静态表 6-bit Base64 紧凑化（`bundle.z` `137 KB -> 119,721 B`），`w497-stage2 == w497-stage3` 三阶段位级一致且将 `zxc-bootstrap` 从 `12.97 MB` 降至 `12.05 MB`（`wall=11.34s`、`max_rss=334MB`、`STAGE1_SMOKE=PASS`），定向测试与全部门禁全绿，已晋升 `w497-stage3` 为固定 `stage0`。

## Next Queue

1. **置顶优先推进 `SJ-1..5`（[zx_simd_json_plan.md](../../zx_simd_json_plan.md) · 依托本波收回的 `~970 KB` 产物体积余量，先于剩余 `FS-1` / `SH-0..6` / `FS-2..5`）**：
    - `SJ-1`：ZX 正式无溢出中缀位运算、回绕/饱和算术与 `64×64→128` 宽乘全链路落地；
    - `SJ-2`：`Vec<T, N>` SIMD 向量类型与元素级/水平归约原语 + `Stage 0` 晋升；
    - `SJ-3`：可写缓冲 `Slice<T>`/`ByteSlice` 零拷贝原地写入能力（不依赖 `memory.write*`）+ `stage0` 晋升；
    - `SJ-4`–`SJ-5`：纯 RX/ZX 高性能 `std:json`（含乱序键跳表结构体直写、Tape/DOM/stringify/minify、消除 `stringify_value.zx` 应用模式所有权冲突）及 `skills/simd-json-benchmark` 四方量化零退化验收。
2. 随后按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1`..`FS-5` 与 `CB-3`。
