# Wave 584: 完成 `BT-5` 供应链级包能力防火墙、传递链 `grants` 与 `.zxcir` 权限审计

**结论**：完成 `BT-5`（`--wave-gate`，零新语言语法、免重编 `stage0`）：在 `pkg.yaml` 清单解析/格式化、依赖图策略求值、外部原生接口拦截以及编译器纯 ZX 静态权限分析全链路落地默认零权限（`caps: []`、`allow_ffi: false`）与根清单 `grants: [{ via, caps, allow_ffi }]` 逐跳授权，统一覆盖源码包与预编译 `.zxcir` 库。

- **指标**：`PROD_ZIG=+100/-1`（单文件最大 `+50`，`CAP<=50`）、`SEED_NET=+0`、`EFF_RX_ZX=+813`（`prod_add=+1394`，19 新 `.zx` 文件）、`AUDIT=PASS PLAN=OK GATE=wave`、`REPO_RULES=PASS`。
- **清单与格式化**：扩展 `packages/cli/src/package/manifest/` 与 `same_manifest/` 支持依赖对象写法（`version`/`caps`/`allow_ffi`）与顶层 `grants`，严格校验 8 个能力名（`fs`/`http`/`process`/`child_process`/`time`/`random`/`log`/`c_ffi`）与非空 `via` 链，`pkg inspect` 对简写依赖完全兼容且 `zxc format pkg.yaml` 往返无漂移。
- **依赖图策略与 FFI 拦截**：在 `packages/cli/src/package/project/scope/firewall/` 仅消费根/入口本地可信清单（彻底忽略外部依赖自声明的 `caps`/`allow_ffi`/`grants`），按已解析有向依赖图核验 `via` 路径并记录最短链；未授 `allow_ffi: true` 的外部包声明原生/FFI 绑定即阻断并给出可粘贴 YAML 片段，同时对未授 `allow_ffi` 的外部 `.zxcir` 剥离自带 `zxc_standard` 模块防投毒并改由宿主工具链注入受信任标准库。
- **编译器静态防火墙与 `.zxcir` 效果提取**：在 `packages/compiler/src/rx/analysis/context/firewall/` 与 `packages/compiler/src/library/interface/effects.zx` 实现纯 ZX 可达闭包按包归因检查（跨外部包边界不误伤调用方，同时识别 `library:<len>:<instance>:` 预编译库函数），经 50 行薄桥接接入纯 ZX（`entry.zig`）与 RX+ZX（`mixed.zig`）两条编译主路径。
- **验证**：`packages/compiler`、`packages/cli`、`test-package-manifest`、`test-package-install`（含新增 10/10 权限防火墙与 `.zxcir` 端到端用例及原有 `integrity_test`）、`test-package-install-watch` (1/1)、`test-compiled-packages` (13/13)、`test-configuration-formatting` (189/189)、`test-native-packages` (4/4)、`pnpm run test:rules` (53/53)、`pnpm run format:check`、`check_repo_rules.py` 与 `audit_wave.py` 全绿；计划 [plan-584.md](../plans/plan-584.md)，pinned `stage0` 见 [HANDOFF.md](../HANDOFF.md)。
