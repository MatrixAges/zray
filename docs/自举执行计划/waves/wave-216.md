# Wave 216：RX 表达式 `fast_path` 覆盖扩展 + `inference/expr` 直推栈帧 + 5 处前缀截断原位化（Tier 2 按位不动点与 `stage0` 晋升）

> 基线：`7955e9c36` · 新晋固定 `stage0`：**`.zig-cache/verification-tmp/w216-stage2/bin/zxc-bootstrap`**（`11.00 MB` / `11,535,664 B`，`__TEXT = 11,326,721 B`，SHA-256 `8834b2ad3efafd5193b9b4c97a32e35206442448cba20fd522c95d305f1a71f9`，Tier 2 五清单 8,579 文件逐字节一致）· `PROD_ZIG: +0 -0 NET=+0`、`SEED_NET=+0`、`EFF_RX_ZX=+1139`（`new_files=14`、`unref=0`、`micro_wrap=0`）、零新增四类越界、`packages/core/` 与 `packages/genz/src/analysis/uniqueness/atomic/` 零改动、零 `[PROBE]`/`worktree`/`--serve`/`zig` 残留。

## 1. 根因定位与实际改动

1. **`HistAlloc` 根因**：Wave 215 后 `RxExecuteInference` 内仍分配 `210.3 MB`（`814,332` 次），其中：（1）`expression/fast_path/parse.zx` 对 `{...}` 对象、比较/`&&`/`||`、`!x`、带组合元素 `[...]`/`[]` 及数字/字符串字面量未命中，15,294 条 RX 属性表达式仅命中 46.3%，余下 53.7% 触发全量 `ExprParser`（`104 B ExprNode` + `120 B ExprFrame`）；且顶层单节点原子也用 `.push` 分配 `832 B`；（2）`inference/expr/` 多处通过 `stack/finish_state` + `push_all` 先构造临时 `Frame[]` 切片再拷贝进主栈并丢弃，外加 5 处 `.slice(0, count)` 归零 `.cap`。
2. **Wave 216 两条正交轨道**：
    - **Track 1（`packages/compiler/src/rx/analysis/expression/fast_path/` 扩面）**：
        - `parse_atom.zx` / `parse_base_atom.zx` / `parse_literal.zx` / `scan_fields.zx` / `is_ident_start.zx`：新增 `!` 前缀一元运算（含连续 `!` 迭代）、十进制 `Number`、简单双引号 ASCII `String`，并为 `nodes.length == 0` 的 1–2 节点简单原子直接构造 `[n0]` / `[n0, n1]` / `[inner, unary]` 紧凑切片以规避 `832 B` 预分配。
        - 新增 `parse_expr.zx` / `parse_term.zx` / `scan_op.zx` / `emit_binary.zx`：覆盖比较（`==`, `!=`, `<`, `<=`, `>`, `>=`）、`??` 链与同类 `&&`/`||` 链（不超过 3 项条件词，超长/混用运算符/`=>`/单 `=`/单 `?` 均干净回退全量解析器与 `lint`）。
        - `parse.zx` / `list_step.zx` / `object_step.zx` / `open_child.zx` / `advance_container.zx` / `close_container.zx` / `build.zx` / `model.zx`：基于显式 `ContainerFrame` 迭代栈（上限深度 32）与 `flushExtra` 连续缓冲支持 `[]`、嵌套 `[...]` 与 `{ k: v, ...spread }`，其余语法统一回退。全仓 `.rx` 值表达式快速路径静态覆盖率由 `46.3%` 提升至 **`90.17%`**（`13,680 / 15,171`；总 `{...}` 表达式 `16,731 / 18,671 = 89.61%`）。
    - **Track 2（`packages/compiler/src/rx/analysis/inference/expr/` 直推栈帧 + 5 处前缀截断原位化）**：
        - 新增 `stack/finish_direct.zx` 取代 `stack/finish_state.zx` + `stack/push_all.zx`（核实零引用后 `git rm`）；重构 `head/push_post.zx`、`comp/{prep_object,prep_list,prep_binary_val,coalesce_frames,index_done_frames,match_head_frames,match_body_frames,obj_part_push}.zx`、`leaf/{field_leaf,leaf_prepare,number_or_null_leaf}.zx`、`stack/{bool_and_or_frames,cond_frames,guarded_push,return_eval_frames}.zx` 直接将帧 `.push` 至主 `stack: Frame[]`，同步更新 `{coalesce_expect,eval_branch,eval_comp,eval_node,eval_node_compound,eval_node_leaf}.rx`（维持 `pop_top` 所有权剥离不破坏图唯一性）。
        - 5 处前缀截断原位保留 `.cap`：`inference/expr/stack/pop_facts.zx`、`constraints/infer/flow/{finish_case,truncate_bindings}.zx`（`splice` 尾截断）、`flow/pop_selection.zx` 与 `bind/init_merge.zx`（`pop()`）。

## 2. 已验证指标对比（对比 Wave 215 与 `w213-stage2` 基线）

1. **编译器二进制与 `smoke_stage1.py`（`w216-stage2`）**：
    - 二进制：**`11,535,664 B`（`11.00 MB`）**，`__TEXT = 11,326,721 B`（较 Wave 215 `11,327,017 B` 再降 `-296 B`，较 `w213-stage2` **`-21,808 B`**；`__DATA = 709,200 B`）。
    - `smoke_stage1.py`（`main.json`，红线 `<= 1200 MB / <= 12s / <= 13 MB`）：
        - `w216-stage1`：`wall=8.05s max_rss=234MB bin=11.00MB STAGE1_SMOKE=PASS`。
        - `w216-stage2`（2 轮）：**`6.53s / 240 MB / 11.00 MB`**（`infer 2048ms, emit 3223ms, write 261ms`）与 **`6.17s / 240 MB / 11.00 MB`**（`infer 2057ms, emit 3228ms, write 307ms`），较 `w215-stage2`（`253–254 MB`）再降 **`-13 to -14 MB`**，较 `w213-stage2`（`266–267 MB`）累计降 **`-26 to -27 MB`**（`STAGE1_SMOKE=PASS`）。

2. **完整 `manifests/execution.json`（`ZXC_PROFILE=1` + `/usr/bin/time -l`）**：
    - 峰值 RSS：**`354,238,464 B`（`337.8 MiB`，footprint `349,619,112 B`）** —— 较 Wave 215 `426.8 MiB` 净降 **`-89.0 MiB`（`-20.9%`）**，较 Wave 214 `469.5 MiB` 净降 **`-131.7 MiB`**，较 `w213-stage2` `573 MiB` 累计净降 **`-235.2 MiB`（`-41.0%`）**！
    - 端到端耗时：**`7.44s real`**（`35.29s user / 3.26s sys`，`infer 2,737 ms / emit 4,126 ms / write 284 ms`）。
    - 关键分阶段：`03d_solver_done max_rss=+337 MB cur_rss=+183 MB`（`w215` `+426 / +216 MB`，瞬态再降 **`-89 MB`**）；`03e_compile_done max_rss=+337 MB cur_rss=+229 MB`（`03e` 尖峰完全消失）。

3. **Tier 2 三阶段按位不动点与全冷 `N=4` 端到端 `zray -> bin` 自举实测**：
    - 按位不动点：`sha256(w216-stage2) == sha256(w216-stage3) == sha256(cold_stage3) == 8834b2ad3efafd5193b9b4c97a32e35206442448cba20fd522c95d305f1a71f9`；五清单（`main` 4,016 + `execution` 3,990 + `io` 280 + `host` 292 + `standard_abi` 1 = **`8,579` 个生成文件**）逐字节 **`0 diffs`（`PARITY_EXACT`）**。
    - 全空缓存（空 `--cache-dir` + 空 `ZIG_GLOBAL_CACHE_DIR`）`N=4` `zig build bootstrap-stage`：**`98.39s real`**（`231.06s user / 12.46s sys`，含全新冷编 Zig `std`/`builtin`） / **`944,209,920 B`（`900.47 MiB`）** max RSS（`peak memory footprint 14,467,600 B`）；与 `w213-stage2` 对比（仅空 `--cache-dir` `68.68–68.77s / 898.3–906.3 MiB`）处于同级低峰并确认下游瓶颈 `~90%` 位于 Zig/LLVM 编译链接阶段。
    - 已将 **`w216-stage2`** 晋升至 `.zig-cache/.cleanup-keep` 第 1 行默认固定 `stage0`。

4. **用户程序端到端 `zxc build calc.zx --mode app --optimize small`（`packages/cli/zig-out/bin/zxc`）**：
    - 全冷（`--no-cache`，空工具链/zig/zxc 缓存）：**`3.93s real`**（`1.86s user / 1.41s sys`） / **`326,139,904 B`（`311.03 MiB`）** max RSS / `77,431,264 B` footprint / `167,272 B` bin，输入 `40` 输出 `42`。
    - 缓存填充（空 zig/zxc 缓存）：**`4.06s real`**（`1.89s user / 1.45s sys`） / `326,664,192 B`（`311.53 MiB`） max RSS，输出 `42`。
    - 暖缓存换 `--out` 重编：**`0.68s real`**（`0.63s user / 0.10s sys`） / `176,586,752 B`（`168.41 MiB`） max RSS / `6,029,720 B` footprint，输出 `42`。

5. **全套回归测试与门禁（`-Dstage0=w216-stage2 -Dgenerated-partitions=4`）**：
    - `verify_tier1.py` `[1/12]`–`[8/12]`（`bootstrap-stage`、`stage1 smoke`、`compiler test`、`pkgs build`、`cli build`、`cli test`、`test-arena` ReleaseSafe、`test-verification`）及 `[9/12]` Batch A 7/8 项（`826/830`，仅 `test-rx-task-output` 呈与 `2620ea2cb`/`w204-stage2`/`w211` 完全一致的历史基线 32/36 失败，零新增回归）全部 PASS；
    - 另全绿通过 Batch B（`test-reduce-floating` 381/381、`test-filter-traces`、`test-map-traces` 156+42）+ `test-ownership-contracts` + `test-loop-string-copy` + `test-midend-opt` + `test-map-set` + `test-module-generation`（100% PASS），以及 CLI `store_paths_test.ts`（16/16 PASS）与 `watch_test.ts`（1/1 PASS）。
    - 门禁：`REPO_RULES=PASS`、`AUDIT=PASS POW=EXEMPT(diagnosis)`。

## 3. 下一步重点（Wave 217）

1. **继续压缩端到端 `zray -> bin` 冷耗时与 RSS（针对 ~90% 下游 LLVM/Zig 开销及剩余 `03d` `~154 MB` 瞬态）**：
    - **端到端 LLVM/Zig 负载（影响 `bin/zxc-bootstrap` `900.5 MiB` / `68.7s+` 与 `main` `types.zig` / `part_*.zig`）**：对已晋升的 `w216-stage2` 运行生成的 `main` / `execution` 产物做结构体积剖析（`types.zig`、`types/*.zig`、`part_0..3/*.zig` 残余 `fromSlice`/死类型/大结构体传值/热路径分配），选取最高杠杆小切片试点提速减内存。
    - **剩余 `03d` `~154 MB`（`183 -> 337 MB`）**：按需用短时探针核查 `constraints/infer/prepare_request`（是否仍将全项目 ~1,000 模块 `ExprTree` 同时常驻 `arena`）或 `collect/solve` 剩余分配点。
2. **历史 7 项基线红灯排查 / 整文件自举队列**：`test-rx-task-output` 历史 4 项与 `SH4-1`（`rx/{schema,steps,root,modules}.zig`）各自独立立波推进，绝不与性能/ABI 优化波混做。
