# 性能与体积收口计划（`plan-526.md`）：`zxc-bootstrap` 标准库目录拆分压缩与死 Facade 清理（`--diagnosis-gate`）

## 目标与基线

- **Pinned `stage0`**：`/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap`（`12.20 MB`，严禁修改或删除）
- **基线提交**：`dbc4005a7`（`bin=12.87 MB`, `wall=11.84s`, `max_rss=417 MB`; `__TEXT.__text=12,092,636 B`, `__TEXT.__const=858,400 B`）
- **目标**：纯体积/速度修复与死接口清理波（`--diagnosis-gate`，与新功能自举波严格分离）。将 `zxc-bootstrap` 拉回 **`<= 12.60 MB`**、`wall < 11.5s`，完整保留用户态 `zxc` CLI 全部 15 个 `kind: "source"` `std:*` 模块，`unref == 0`，补测一次冷态 `zray -> bin` 基准。
- **硬约束**：`ZXC_RESIDENT_GENERATOR=0`；严禁放宽 `smoke_stage1.py` 阈值或使用 `--allow-perf-regression`；严禁子代理运行 `zig build` 或无路径 `zxc format --write`；零新增四类越界写法；`entries.zig`、`commit_fn`、`op_switch`、`cg_store` 均净变 `<= 0`。

## 并发轨道（严格互斥 `--owns`）

- [x] **Track 1（标准库源码目录拆分规范化 + 单遍 `"std:"` 扫描加速）**
    - **OWNS**：`packages/compiler/build/standard.zig`、`packages/compiler/build/generate_parser.zig`、`packages/compiler/src/zx/modules/standard_sources.zig`、`packages/compiler/src/zx/modules/standard_sources/`
    - 在 `generate_parser.zig` 标记 `pub const is_bootstrap_generator = true;`；
    - 在 `standard.zig` 将目录结构规范化为 `ModuleMeta[]` + 紧凑 `Entry[]`（消除每文件重复切片），并生成 `full`（全部 15 个 `kind: "source"` 模块，`bundle.z`）与 `bootstrap`（仅 `std:cli`，`bundle_bootstrap.z`）双命名空间供惰性 `@embedFile` 选用；
    - 在 `standard_sources.zig` 按 `is_bootstrap_generator` 选择 `data.bootstrap` 或 `data.full`；
    - 在 `standard_sources/discover.zx` 对每个源文件先做单次 `"std:"` 前缀判定并按 `module_metas` 遍历（消除 15×623 重复扫描）。
- [x] **Track 2（`rx/facade` 6 个死操作与卫生清理）**
    - **OWNS**：`packages/compiler/src/rx/facade/`、`packages/compiler/src/rx/schema/attribute/classify.rx`、`packages/compiler/src/rx/path_kind/validate.rx`、`packages/compiler/src/rx/root.zig`、`packages/lint/build.zig.zon`
    - 移除 `rx/facade/{facade.rx,model.zx}` 中 6 个零外部引用操作：`RxAstReferenceNext`、`RxIfSchema`、`RxSwitchSchema`、`RxModuleSchema`、`AttributeRole`、`PathKind`（保留被内部直调的底层 ZX 实现）；
    - 删除 `rx/schema/attribute/classify.rx` 与 `rx/path_kind/validate.rx` 两个失效 1 行包装；
    - 移除 `rx/root.zig` 中零调用的 `normalizeStorePath` / `Paths.normalizeStore`（保留 `validateSource` 的 `.store` 分支）；
    - 移除 `packages/lint/build.zig.zon` 未使用的 `.dsl` 依赖。
- [x] **Track 3（`zx/modules/facade` 14 个死操作清理）**
    - **OWNS**：`packages/compiler/src/zx/modules/facade/`
    - 移除 14 个零外部引用操作：`byte_index_slot`、`project_export_merge`、`project_public_exports`、`project_source_selection`、`resolved_name_lookup`、`semantic_cache_admit`、`semantic_cache_layout`、`semantic_cache_open`、`semantic_cache_seal`、`semantic_cache_version`、`type_builder_isolate`、`type_index_refresh`、`origin_validation`、`type_batch_resolution`；
    - 保留 `type_query` 与 `standard_sources`（不跨轨触碰 Track 1），清理因移除操作而变空/无引用的 `facade/` 内分派与模型文件，并回报被解除引用的外部目标路径供主控在全仓 `unref` 检查后清理。

## 串行集成、验证与收口

- [x] 清理全部 3 个子代理，串行构建 `stage1`（`bootstrap-stage` `ReleaseSmall`）并核验 `size -m` 体积下降（`12.87 MB → 12.50 MB`，`-396,400 B`）；
- [x] 跑 `--report-unreferenced --workspace` 清理因删死 facade 操作而新增的 10 个零引用死 `.rx`/`.zx` 文件与 3 个导出类型，串行重建 `bootstrap-stage` + `pkgs` + `cli`（`ReleaseSafe`），复验 `manifests=7 files=0 exports=0`（`13350/13361`）；
- [x] 跑通 `compiler` 单测、`packages/test` 定向套件（`test-rx-text`、`test-rx-inference` `ReleaseSmall`、`test-standard-cli`、`test-standard-json-app`、`test-standard-regex-app`、`test-standard-compress-app`、`test-shortcut-lint`）、`format.mjs --check`、`zxc format --check`、`zxc lint` 与 `REPO_RULES=PASS`；
- [x] 冷却 15s 后隔离运行 `smoke_stage1.py --timeout 30`（首跑 `13.28s` 含冷启动抖动、`infer=3338ms`，稳态复跑 `STAGE1_SMOKE=PASS wall=11.88s max_rss=416MB bin=12.50MB`、`infer=3389ms emit=7417ms write=397ms`；较目标 `wall < 11.5s` 仍余 `0.38s` 可在后续 `emit` 优化消化），并补测 1 次隔离冷态 `zray -> bin`（`copy_bytes.rx --no-cache`：`6.60s real / 350.1 MB RSS / 518 KB bin`）；
- [x] 更新 `plan-526.md`、`wave-526.md`、`HANDOFF.md`，通过 `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin ...`，提交推送并交回规划下一批自举迁移。
