# Plan 668 — `PW-3`: Clean 3-Stage Bit-Exact Self-Bootstrap Fixed Point & `stage0` Promotion

> Reference: `docs/zx_provider_wrapping_layers_plan.md` (`PW-3`), `PW-1` (`d59346977`), `PW-2` (`8ec2618de`).
> Previous `stage0`: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w665-stage3/bin/zxc-bootstrap` (`15,114,448 B` / `14.41 MiB`, `SHA-256 290adf85e6713acdd1b511c94388af4984bfd5e8a1a566d587f4f63c6c3ca748`).

## 3-Stage Fixed Point & Promotion Checklist (Serial Main Agent Execution)

- [x] **Stage 1**: Clear `bootstrap-functions` caches and build `w668-stage1` (`-Doptimize=ReleaseSmall -Dgenerated-partitions=0 -Dstage0=.../w665-stage3/bin/zxc-bootstrap`).
- [x] **Stage 2**: Clear `bootstrap-functions` caches and build `w668-stage2` (`-Doptimize=ReleaseSmall -Dgenerated-partitions=0 -Dstage0=.../w668-stage1/bin/zxc-bootstrap`).
- [x] **Stage 3**: Clear `bootstrap-functions` caches and build `w668-stage3` (`-Doptimize=ReleaseSmall -Dgenerated-partitions=0 -Dstage0=.../w668-stage2/bin/zxc-bootstrap`).
- [x] **Bit-exact fixed point**: Verify `cmp -s` & `shasum -a 256` confirm `w668-stage2 == w668-stage3`.
- [x] **Isolated 3x Smoke**: Run `python3 scripts/smoke_stage1.py --bin .../w668-stage3/bin/zxc-bootstrap` 3x in idle isolation (`ast_check=PASS`, `STAGE1_SMOKE=PASS`, compare wall/RSS/size vs `w665-stage3`).
- [x] **Full Verification Matrix with `w668-stage3`**: Rebuild root `ReleaseFast` `./zig-out/bin/zxc`, verify `packages/{compiler,pkgs,cli}` tests and `packages/test` suites (`test-state`, `test-rx-formatting`, `test-zx-import-order`, `test-standard-bt9-test-tier`, `test-module-generation`, `test-bounds-proof`, `test-ownership-contracts`, `test-bt17`, `test-mut`) serially under `w668-stage3`.
- [x] **Promote & Closeout**: Update `.zig-cache/.cleanup-keep` & `.zig-cache/verification-tmp/.cleanup-keep`, verify `AGENTS.md` health diagnosis date, pass `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin .../w668-stage3/bin/zxc-bootstrap` + `check_repo_rules.py` + `test_repo_rules.py`, update `wave-668.md`/`HANDOFF.md`/`todos_self_hosted.md` (`[x] PW-3`)/`plan-668.md`, remove temp `w668-stage{1,2}` & `w665-stage3`, commit & push cleanly.
