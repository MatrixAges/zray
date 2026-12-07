# Wave 167：Stage 2C `S2-C1` 三趟中端优化（全 DAG 内联 / SROA、`loop.next` 原地状态与空块 / 别名折叠）

- **阶段**：Carbon 诊断整改期（`Stage 2C` 轨道 `S2-C1` 完结；固定 `stage0` 沿用 `.zig-cache/verification-tmp/stage2b-clean-stage2/bin/zxc-bootstrap`）
- **基线**：`master@87be3cdf4`

## 1. 核心交付（严格零 `.zx`/`.rx` -> Zig 旁路）

1. **Pass 3：空块折叠、未用纯引用绑定/求值跳过与不可变恒等别名消解**：
    - `packages/genz/src/ast/{context/block.zx,finish.zx,body/block.zx}`、`packages/genz/src/analysis/aggregate/{execute/finish_stored.zx,binding/result.rx}` 与 `packages/genz/src/analysis/iteration/scope/build.rx`：语句数与 guard 均为空时直接返回结果表达式，消除冗余 `block_N: { break :block_N v; }` 包装（单模块示例 `block_` 计数由 `286 -> 196`）。
    - `packages/genz/src/zx/{lower.zig,functions/{context,body,scope}.zig,iteration.zig,iteration/execution/frame.zig,scope.zig,scope/reuse.zig}`、`packages/genz/src/analysis/binding/scope/{model,select}.zx`、`packages/genz/src/analysis/functions/context/scope.zx` 与 `packages/genz/src/analysis/scope/bindings/{alias_candidate,alias_borrowed,collect,next,prepare_bindings,prepare_scope,publish_binding,skip_binding,...}`：传播 `mutable_symbols` soundness 约束与作用域内 `aliased_used`，对不可变恒等引用绑定直接消除局部复制。
    - `packages/genz/src/analysis/statements/emit/{skip_binding.zx,skip_evaluate.zx,run.rx}`：对控制块未使用的纯 `ExpressionKind.Reference` 绑定与求值提前产出空 span，防止空块折叠后 `_ = ident;` 触发 Zig `pointless discard of local constant`。
2. **Pass 2：`loop.next` 独占状态原地字段赋值（零 `var updated_` 与回写）**：
    - `packages/genz/src/zx/{lower.zig,iteration.zig,scope.zig,scope/reuse.zig}`：下传 `loop_state_symbol` / `loop_state_in_place`，并在捕获闭包包裹 `OuterScope -> result: InnerScope` 间透传 `incoming_loop_state`。
    - `packages/genz/src/analysis/scope/reuse/{model,enabled,initialize,create,select,run_plan,plan,verify_in_place}` 与 `packages/genz/src/analysis/scope/bindings/{prepare_aliases,prepare_scope,...}`：新增 `verify_in_place.zx` 强制闭链校验 `scope.result` 沿 `Reference` 唯一汇聚回 `in_place_state` 后启用直接字段改写。
    - `packages/genz/src/analysis/iteration/workflow/execute/{flow_model,update_model,advance,step_result,assignment_value,assignment,discard_step}`：当 `projectStateOwnership` 未额外分配状态局部时消除 `loop.next` 后的 `var updated_` 及逐字段回写拷贝。
3. **Pass 1：全 DAG 迭代自底向上内联、Tuple/Object SROA 与立即字面量投影折叠**：
    - `packages/genz/src/analysis/inline/{order.zx,plan.zx}`：以迭代三色 DFS 构建逆后序调用 DAG 与环检测（替代原 `child >= caller` 前向拒收）。
    - `packages/genz/src/analysis/inline/sroa/{slot,scan_use,check,apply}.zx`：将聚合标量替换拓展至多字段 `Tuple` 与 `Object`。
    - `packages/genz/src/analysis/inline/expression/{pure_leaf,fold,build}.zx`：对兄弟元素均为纯叶子的立即 `TupleField(Tuple(...))` / `Field(Object(...))` 投影直接折叠。
4. **回归单测覆盖**：
    - 新增 `packages/test/tests/ir/s2c1_midend_test.zig` 并接入 `packages/test/build.zig` 的 `test-midend-opt`（并入 `compiler-core-tests`），覆盖未用纯引用跳过、空块与恒等别名折叠、可变循环状态负例、`loop.next` 直接及捕获包装原地修改/条件回退/列表循环、多模块自底向上 DAG 内联及 Tuple/Object 字面量投影折叠。

## 2. 实测指标、测试与审计门禁（`main.json`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）

| 指标                                      | 基线（`wave166` `stage1`）               | 本波实测（`stage1` / `stage2`）                                                    | 变化幅度                      | 门禁               |
| ----------------------------------------- | ---------------------------------------- | ---------------------------------------------------------------------------------- | ----------------------------- | ------------------ |
| 墙钟耗时 (`wall`)                         | `7.33s`（`ZXC_PROFILE=1` `7,054 ms`）    | `stage1` `9.78s`；`stage2` **`8.56s`**（`ZXC_PROFILE=1` **`7,077 ms` / `7.08s`**） | 冷配对剖析 `+23 ms`（持平）   | `<= 12.00s` PASS   |
| 函数体生成 (`06b_funcs_done`)             | `819 ms`                                 | `stage2` **`754 ms`**                                                              | **`-65 ms`**（**-7.9%**）     | PASS               |
| `stage1` 自举 `emit`（`bootstrap-stage`） | `6,054 ms`（`stage0`）                   | **`4,161 ms`**（`stage1` 编 `stage2`）                                             | **`-1,893 ms`**（**-31.3%**） | PASS               |
| 峰值 RSS (`max_rss`)                      | `531–534 MB`（`ZXC_PROFILE=1` `537 MB`） | `stage1` `599 MB`；`stage2` **`534 MB`**（`ZXC_PROFILE=1` **`533 MB`**）           | `-4 MB` vs 基线剖析           | `<= 1,200 MB` PASS |
| 二进制体积 (`bin`)                        | `12.43 MB`                               | `stage1` `12.43 MB`；`stage2` **`11.63 MB`**                                       | **`-0.80 MB`**（**-6.4%**）   | `<= 13.00 MB` PASS |

- **Tier 1 全量验证**：
    - `smoke_stage1.py --timeout 30`：`stage1` 与 `stage2` 均通过（`STAGE1_SMOKE=PASS`）；clean `stage2` 四分片全编通过（0 Zig 错误）。
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4`：全绿通过。
    - `packages/test` 分批验证（`-j4 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：`test-midend-opt`、`test-contracts`、`test-type-validation`、`test-persistent-cache`、`test-semantic-cache`、`test-library-link`、`test-arena`、`test-verification`、`test-rx-runtime` 全绿通过。
- **治理与审计门禁**（登记必填项）：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS POW=EXEMPT(diagnosis)`
    - 总 Zig 净增删行：`+104 -2`（`PROD_ZIG NET=+102`）| 单文件最大 Zig 净增：`+32`（`packages/genz/src/zx/iteration.zig`）| `seed Zig 净变`：`+0`
    - `EFF_RX_ZX=+577`（`eff +894/-317`，`raw +1325/-402 net +923`，`new_files=12`，`unref=0`，`micro_wrap=0`）；`ptrCast=+0`, `bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `commit_fn=+0`, `cg_store=+0`, `op_switch=+0`, `entries=+0`, `diff_check=ok`, `extra_wt=0`, `serve_procs=0`, `zig_procs=0`
    - `check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`
