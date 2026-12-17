# 独立待办计划：消除 `1.34 MB` 零填充错误联合 `__const` 膨胀、取消桥接强制内联与 Tier 2 `stage0` 晋升

> **对应定位**：性能优化与产物体积收回专项波次（依 `AGENTS.md` 与功能/自举删 Zig 波次严格分离，走 `--diagnosis-gate`）
> **当前引导器**：`.zig-cache/verification-tmp/w495-stage3/bin/zxc-bootstrap`（`12.92 MB`，`__TEXT.__const = 1,379,024 B`）；Wave 496 后 `w496-stage1` 逼近红线（`12.97 MB / 13.00 MB`，`bundle.z = 137 KB`）
> **计划调整记录（实证反馈驱动）**：
>
> - 第一轮尝试的“限制跨分区种子拷贝上限 `512 B` + 下调 `pub inline fn` 阈值 `192 -> 64`”虽将多余源文件拷贝从 `2.85 MB` 压至 `151 KB`，但实测将单调用方内联函数转为跨分区 `@export` thunk 后触发 `bridge.zig` 调用点 `inline fn` 展开，`w497-stage2` 体积不降反升（`13.01 MB`、`wall = 11.98s`）；
> - 随即回退旧 `M1`/`M2`，经 `otool`/`nm` 与 Zig 0.17.1 基准实测定位出**真正根因**：`w495-stage3` `__TEXT.__const` 中 `1,343,874 B`（`97.5%`）均为纯零字节（`Error!BigStruct` 返回 `return error.<Name>;` 时 LLVM 为整块错误联合生成全零只读常量并 `memcpy`），结构化改写为局部运行时错误块可将 `40 KB` `__const` 直接压至 `0 B` 且 `__text` 同步缩减 `~39%`；同时去掉 `bridge.zig` `Forward.forward`/`take0..take16` 上的 `inline` 消除 `469` 处调用点膨胀。
> - `M3`（`std:url` IDNA/NFC 静态表 6-bit Base64 紧凑化）已通过全套 6 组 URL/IDNA/NFC 校验且实测将 `bundle.z` 从 `137 KB` 降至 `119.7 KB`、`w497-stage1` 降至 `12.95 MB`，予以保留。
> - 第二轮中取消 `bridge.zig` 内联转发器（`M2'`）在第一阶段即导致 `+79 KB` `__text` 与生成阶段耗时回退（`12.95 MB -> 13.03 MB`、`wall = 15.36s`），故撤回 `M2'`，保留 `M1'`（AST 错误返回改写）与 `M3`（IDNA 紧凑表）。
> - 第三轮实测 `rewrite_error_returns.zx` 因在循环中更新 ~100 个切片字段的 `Ast` 结构体而生成了 130 KB 巨型函数并拖慢文本发射，故改为直接在 `genz/src/printer/` 中零拷贝、O(1) 判定并直接吐出结构化 `Frame[]` token 序列（`M1''`），完全免去任何 `Ast` 拷贝。
>   **严格门槛**：`--diagnosis-gate`（`AUDIT=PASS`、4 条防退化硬阻断净变 `<= 0`、保留单 `.zig` 净增 `<= +50`、四类越界零新增、`unref == 0`、`stage2 == stage3` 三阶段位级不动点、`wall <= 11.8s`、`max_rss <= 1200 MB`、`bin <= 12.30 MB` 目标 `11.5–12.0 MB`）。

---

## 模块清单与并发轨道

### Round 1（保留已验证的 `M3`，推进 `M1''`）

- [x] **M1''：`genz/printer` 零拷贝 token 帧直接输出运行时错误返回块**（`W1''` · `--owns packages/genz/src/printer/model/token.zx --owns packages/genz/src/printer/text/token/const.zx --owns packages/genz/src/printer/text/token/index.zx --owns packages/genz/src/printer/text/emit_token.zx --owns packages/genz/src/printer/error_return_frames.zx --owns packages/genz/src/printer/statement/value.zx --owns packages/genz/src/printer/expression/control.zx`）
    - [x] 在 `Token` 与 `emit_token.zx` 中加入 `ErrorReturnBlock`（`"zx_err_b_"`）与 `ErrorReturnVar`（`"zx_err_"`），新增 `error_return_frames.zx` 直接组装结构化帧序列输出 `return zx_err_b_<n>: { var zx_err_<n>: @TypeOf(err) = err; _ = (&zx_err_<n>); break :zx_err_b_<n> zx_err_<n>; };`。
    - [x] `statement/value.zx` 与 `expression/control.zx` 仅做 `O(1)` `tags[value] == ExpressionsKind.ErrorValue` 判断并转交 `errorReturnFrames`，零 `Ast` 拷贝与额外分配。

- [x] **M3：紧凑编码 `std:url` Unicode 18.0.0 IDNA/NFC 静态表并同步表读取器**（`W3` · 已于上一轮通过全部 6 套 URL/IDNA/NFC 回归验证，`bundle.z` `137 KB -> 119.7 KB`）
    - [x] 完整保留 `packages/std/src/url/host/idna/data/license.txt`；27 个分片文件收口为 7 个无损定宽 6-bit Base64 单表 `.zx` 模块（`git rm` 20 个分片文件与已无人引用的 `hex.zx`，新增 `b64.zx`）。
    - [x] 全部 6 套 `packages/test` URL/IDNA/NFC 定向测试（含 6,396 条 `test-url-idna`、20,171 + 293,187 条 `test-url-nfc`、`test-url-api-library`/`test-url-api-native` 各 6,193 条）一次通过。

### Round 2（主控串行全链验证、三阶段不动点与新 `stage0` 晋升）

- [x] **M4：编译器单测、三阶段不动点编译、定向 stdlib 回归与新 `stage0` 晋升**
    - [x] `packages/compiler` `zig build test` 通过。
    - [x] `w497-stage1`（`12.95 MB`, `11.37s`）-> `w497-stage2`（`12.05 MB`, `11.35s`）== `w497-stage3`（SHA-256 `0a26c19adb058529858f9e10100e8d48c29a8917143cb8185cd6c735d99aac4d` 位级一致，`bin = 12.05 MB / 12,639,152 B`、`__TEXT.__const` `1,499,632 B -> 663,104 B`、`wall = 11.34s`、`max_rss = 334 MB`）。
    - [x] 以新 `w497-stage3` 重编 `packages/cli` 并定向验证 `test-standard-json`、`test-standard-cli`、`test-url-idna`、`test-url-api` 全过。
    - [x] 固定 `w497-stage3` 至 `.cleanup-keep`、清理临时阶段目录，确认 `unref == 0`、`AUDIT=PASS`（`--diagnosis-gate`）、`REPO_RULES=PASS`、`test:rules` 全绿；提交推送后直接衔接下一步计划。
