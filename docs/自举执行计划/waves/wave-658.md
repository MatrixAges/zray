# Wave 658 Summary (`[x] MP-3` Clean-Cache 3-Stage Self-Hosting Promotion)

**Result**: Completed `[x] MP-3` — clean-cache three-stage monolithic `ReleaseSmall` (`-Dgenerated-partitions=0`) self-compilation converged bit-for-bit across all three stages (`stage1 == stage2 == stage3`), passed 3x idle isolated `smoke_stage1.py`, promoted `w658-stage3` as the new pinned `stage0`, and passed all downstream package builds, root `ReleaseFast`, and module path/prefix/formatting/lint verification suites.

- **Metrics**: Monolithic `ReleaseSmall` `w658-stage1 == w658-stage2 == w658-stage3` bit-exact **`14,983,136 B`** (`14.29 MiB`, `SHA-256 4b3e152a18ac6692ef5c2cfde623ba094e61e5e839e33f84fca3171732c9802e`); 3x idle `smoke_stage1.py`: **`10.12s / 253MB`**, **`10.08s / 253MB`**, **`10.14s / 253MB`** (`ast_check=PASS`, `-1MB` vs `w657`, flat RSS curve); root `./zig-out/bin/zxc` (`ReleaseFast`, `stage0=w658-stage3`) **`30,973,120 B`**.
- **Verification**:
    - Built & passed `packages/pkgs` (`ReleaseSmall`), `packages/compiler` (`zig build test -Doptimize=ReleaseSmall`), and `packages/cli` (`zig build test -Doptimize=ReleaseSmall`) using `stage0=w658-stage3`.
    - Passed `packages/test` steps `test-mp1-paths`, `test-mp2-prefixes`, `test-zx-import-order` (`115/115` ZX container/formatting + CLI order), `test-rx-formatting` (`58/58` + execution parity), and `mp2_prefixes_lint_test.ts` (`4/4`) against `w658-stage3` / `./zig-out/bin/zxc`.
- **Promotion & Cleanup**: Updated `.zig-cache/.cleanup-keep` to pin `w658-stage3` (`w654-stage3` and temporary `w658-stage{1,2}` removed); `plan-658.md`, `todos_self_hosted.md`, `zx_module_path_prefixes_plan.md`, `HANDOFF.md`, `audit_wave.py` (`--diagnosis-gate`), `check_repo_rules.py`, `test_repo_rules.py`, and `git diff --check` verified.
