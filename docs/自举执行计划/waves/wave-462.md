# Wave 462: EU-1b-1 — 修复 `.rx` 多包物理根判定并迁移 Batch A 应用测试至 `.rx`

**结论**：完成 `[x] EU-1b-1`：修复 `packages/cli/src/cli/rx/collection` 对 `.rx` 入口跨包导入已安装缓存依赖（`ZXC_CACHE_DIR`）或工作区兄弟包误报 `physical module file escapes the project root` 的真实缺陷（改按所属 `package_scopes` 真实根路径校验，同时严格保留未声明包及单目录越界拦截）；并将 `build_modes`、`toolchain`、`zlib`、`targets`（`napi`/`wasm`/`simd`/`application_json`）、`library_publish`、`compiled_packages`、`package_install`、`package_manifest/import_test` 与 `package_native` 应用构建夹具全部迁移至 `.rx` 入口（保持所有 `--mode lib` 与 ZX 导入覆盖不变）。`18` 组测试套件与 `49/49` 规则测试全部通过。

- **Build**: 编译器未改动（沿用固定 `w454-stage3`），`packages/cli` 使用 `-Doptimize=ReleaseSmall -Dstage0=w454-stage3` 一次编译通过，`REPO_RULES=PASS`，`AUDIT=PASS`
- **Verify**: `test-rx-cli`、`test-compiled-packages`、`test-package-manifest`、`test-package-install`、`test-package-install-watch`、`test-native-packages`、`test-native-aliases`（10/10）、`test-napi-protocol`、`test-napi-bindings`、`test-wasm-protocol`、`test-simd-semantics`、`test-application-json`、`test-build-modes`、`test-library-{publish,entry,native-publish,rx-boundary,barrel}` 与 `pnpm run test:rules`（49/49）全绿（另登记 `test-application-json-gateway` 旧基线问题于 `todos_self_hosted.md`）

## 核心改动

- **RX 多包物理根校验修复（`packages/cli/src/cli/rx/collection/{host.d.zx,files/read.rx}`, `packages/cli/src/cli/rx/collection.zig`）**：`resolveCollectionPhysicalPath` 按 `ImportScope.root("")` 解析文件所属包物理根目录并传入 `read.rx` 的 `ops.relative` 校验；无匹配包作用域时回落 `$in.physical_root`。
- **Batch A 应用构建夹具迁至 `.rx` 入口（`packages/test/tests/{build_modes,toolchain,standard/zlib,targets,library_publish,compiled_packages,package_install,package_manifest,package_native}/**`）**：新增 3 处局部 `.rx` 包装辅助文件，避免使用保留文件名 `app.rx`，处理 `void` 输入/输出形态并保留全部原有行为与缓存测试断言。
- **Diff**: 31 modified + 3 new test helpers，生产 Zig `+12` 行，`unref=0`，零 `--serve` 或 worktree 残留。
