# Wave 418 (`perf`: Origin-Aware Loop Assignment Splitting)

**结论**：完成循环进位赋值按 `zx_origin` 可达性精确裁剪，消除对无 origin 结构体与 `zx.Slice(T)` 列表的无条件逐字段 `.ptr`/`.len`/`.cap` 展开，冷三阶段不动点构建将 `zxc-bootstrap` 从 `12.97 MB` / `__TEXT=13,400,304 B` 压降至 **`12.21 MB` / `__TEXT=12,590,704 B`（净降 `809,600 B` / `790.6 KB`）** 并晋升 `w418-stage3` 为新 `stage0`（为 `S4a` 腾出 ~827 KB `__TEXT` 裕度）。

- **Stage0 & Verify**：冷三阶段不动点 `w418-stage2 == w418-stage3`（SHA-256=`6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`，`BIN=12,799,600 B` / `12.21 MB`，`Segment __TEXT=12,590,704 B < 13,418,496 B`）；`smoke_stage1.py`（`w418-stage2`）`wall=10.25s max_rss=281MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；7 核心包 `zxc lint --no-comments` 全 `exit=0`；`test-ownership-contracts`、`test-loop-string-copy`、`test-collections-find-append`、`test-state`、`test-state-runtime`（22/22）、`test-rx-state-app`（8/8）与 `TIER1_VERIFY=PASS (12/12, 310.8s)` 全绿；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **Origin 可达性判定（`genz/analysis/iteration/assignment/needs_split.zx`）**：新增 `needsSplit({ facts, type_id })`，仅对确实拥有 `zx_origin`（`!pruned` 的 `Kind.Object`/`Kind.Tuple`）或其字段子树可达 `zx_origin` 的聚合值执行逐字段拆解；对 `Kind.List`（`zx.Slice(T)` 仅含 `ptr`/`len`/`cap`）及纯 `element_storage`-pruned 聚合体直接走整体单次赋值，并删除冗余 `list.zx`。
2. **`element_storage` 事实透传**：在 `assignment/model.zx` `Facts` 增补 `element_storage: bool[]`，经 `emit_update.rx` 与 `continuation/restore_emit.zx` 传入 `initialize.zx` / `collect.zx`，并在 `emit.rx` / `recover.rx` 向 `project_fields` 保留 `.pick("types", "selected")` 精确切片。
3. **`S4a` 试点补丁隔离归档**：按“性能修复与功能波分离”原则将先前单根 `S4a` 试点改动归档于本地 `.zig-cache/verification-tmp/s4a_pilot/`，待下一波基于轻量化 `w418-stage3` 结合去重 helper 实施。

- **Diff**：`PROD_ZIG +0 -0 (SEED_NET=0)`，`EFF_RX_ZX +32 (eff +47/-15, raw +81/-56)`，新增 `needs_split.zx`、物理删除 `assignment/list.zx`；全仓 `7` 个源码文件 + `history` 指标轮转变更。
