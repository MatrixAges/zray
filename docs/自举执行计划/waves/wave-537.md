# Wave 537: `FS-2d` Privileged Typed Zig `std.*` Bindings (`std:sys/*`)

结论：**PASS** — 端到端落地 `FS-2d`（`std:sys/{io,http,crypto,compress,process}` 特权类型化能力模块、编译期与 `zxc lint` 路径隔离边界、RX `<Provider>` 能力白名单、合成 `standard.zx` 排除），完成 `FS-2` 全项并晋升三阶段逐字节不动点 `w537-stage3`（解锁 `FS-3` 与 `FS-5`）。

- **指标**：`stage0=w537-stage3` (`12.80 MB`, `13,422,032 B`, `+0 B` vs `w536-stage3`, 余 `0.20 MB` / `13.00 MB`) · SHA-256 `9cb719416ecd77b09046b16a830b70f3b4a6cbb97a6d2c5ced5006c9f2c9ed51` (`stage1 == stage2 == stage3`) · 隔离 `smoke_stage1.py` 4 连 `11.74s/420MB`、`11.41s/421MB`、`11.41s/421MB`、`11.38s/420MB` · `unref=0` (`manifests=7, all=13395, reachable=13863, exports=11374`) · `REPO_RULES=PASS` · `format.mjs --check` PASS · `AUDIT=PASS` (`--diagnosis-gate`, `SEED_NET=+0`)
- **验证**：`test-fs2d` (9/9) / `test-fs2c` / `test-fs2b` / `test-ergonomics` / `test-ownership-contracts` / `test-toolchain` (8/8) · `test-standard-resources` (`ReleaseSmall -j1`, HTTP 70/70, stdio 50/50) · `compiler` (`test ReleaseSmall`) / `pkgs` (`ReleaseSmall`) / `cli` (`install test ReleaseSafe -j2`) 全绿。
- **核心改动**：
    - `packages/std`：新增 `interfaces/sys/{io,http,crypto,compress,process}.d.zx`、`src/sys/{root,io,http,crypto,compress,process}.zig`（零 `zxc_abi` 耦合、零 `mutable_opaque`、OS 差异收口于 Zig 层），注册 `std:sys/*` 于 `modules.json` 并由 `src/root.zig` 导出 `pub const sys`。
    - `packages/compiler` + `lint` + `cli`：`frame.zig` 新增零分配 `isPrivilegedSpecifier` / `isPrivilegedCallerPath` / `checkPrivilegedBinding`（拒绝任何 `..` 并限定 `std/src/` 或 `cli/src/`）；`validate_cap_provider.zx` 放行 `sys_{io,http,crypto,compress,process}`；`zx_boundary.zx` 与 `fs_checks.zx` 对齐 `zxc lint` 边界；`build/generate_types.zig` 跳过 `std:sys/*` 防止合成 `standard.zx` 越权导入。
    - `packages/test`：新增 `fs2d_privileged_bindings_test.zig` 并在 `build.zig` 接入 `test-fs2d`（覆盖运行态 IO/密码/压缩/进程、HTTP 效果推断、纯函数隔离、`<Provider>` 单态化与 30+ 负向越权/路径穿越用例）。
- **Plan**：[plan-537.md](../plans/plan-537.md)
- **Diff**：8 tracked modified + `packages/std/{interfaces,src}/sys/` + `fs2d_privileged_bindings_test.zig` + `plan-537.md` + `wave-537.md`；`todos_self_hosted.md` 勾选 `FS-2d` 与 `FS-2` `[x]`。
