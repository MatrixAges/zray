# zray

## Core Commands

- Always set `export ZXC_RESIDENT_GENERATOR=0` before running `zig`, `zxc`, or `zxc-bootstrap` (prevents unbounded `--serve` daemon leaks).
- Prefer `python3 scripts/run_bounded.py --timeout <N> -- <cmd>` for build, test, and smoke commands so hung subprocess trees are killed cleanly.
- Stage1 smoke script: `python3 scripts/smoke_stage1.py` (`STAGE1_SMOKE=PASS`, `<= 30s`).
- Split Tier 1 verification script: `python3 scripts/verify_tier1.py` (`TIER1_VERIFY=PASS`; auto-resolves pinned `stage0` from `.zig-cache/.cleanup-keep`, split batches avoid 300s timeout and macOS `-Osafe` SEGV).
- CLI binary: `./packages/cli/zig-out/bin/zxc` (`build`, `check-rx`, `fmt`, `lint`, `verify`).
- Repository rules check: `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve` (`REPO_RULES=PASS`).
- On-demand skill: read [skills/zray-constraints/SKILL.md](skills/zray-constraints/SKILL.md) when confirming architecture boundaries, self-hosting/benchmark criteria, RX/ZX/`<Store>` pitfalls, or Zig 0.17.1/macOS build workarounds.

## Anti-Hang & Process Safety (Always-On)

- **Pre-flight check**: Before launching builds or tests, inspect `manage_task(list)` and lingering `zxc-bootstrap --serve` / orphan processes; clean up first, and never duplicate-dispatch or blindly kill an active task.
- **Short smoke before long chains**: Any newly built `stage1` must pass a `<= 30s` single-manifest smoke test before running `stage2`/`stage3` or large test batches.
- **Banned hang-prone commands**:
    - **NEVER** run `lldb`, `gdb`, or `debugserver` in sandbox, and **NEVER** run `sample` on `-fstrip` binaries (macOS SIP/symbol resolution hangs 30+ minutes); debug crashes with minimal `std.debug.print` breadcrumbs in `ReleaseSafe` or isolated `zig test`.
    - **NEVER** run un-pruned `find` inside `.zig-cache/o` or `node_modules` (use `git ls-files`, `rg`, or targeted paths).
    - **NEVER** directly execute `.zig-cache/args/*` response files containing `--listen=-`.
    - **macOS Zig 0.17.1 linker SEGV**: Avoid `-Doptimize=Debug` or `-Dstrip=false` on `packages/test` targets linking `compiler`; use `-Doptimize=ReleaseSmall` (or `ReleaseSafe` with `.strip = true`).
- **Background timeout caps**: Every background `run_command` MUST set `NotificationTimeoutSeconds` (`<= 60` for debug/smoke, `<= 300` for bootstrap/tests, `<= 900` hard max); never wait indefinitely.

## Wave Execution & Handoff

- **Single-wave `/goal` cap**: Target 45–60 min; hard cap **90 min or 3 compactions** (once hit and core correctness passes, stop expanding scope, remove debug probes, verify, commit, push, and relay).
- **Focused scope & lean startup**: Prefer 1 focused track per wave (<= 30–40 changed files); before dispatching work, keep coordinator startup reads minimal (`HANDOFF.md`, checklist, targeted searches / `agy-fast` batched tools—never bulk-read hundreds of files in the main context).
- **Isolate parallel workers & inline guardrails**: When launching 2+ write subagents in parallel, use `Workspace="branch"` (never share `Workspace="inherit"`) so one broken track cannot block others; always inline the anti-hang rules (`ZXC_RESIDENT_GENERATOR=0`, `run_bounded.py`, no `lldb`/`gdb`/`debugserver`/`sample`, `NotificationTimeoutSeconds`) into every subagent prompt and follow-up debug message.
- **Active timebox alarm & clean separation**: Set a 55–60 min reminder (`schedule`) at `/goal` start to wrap up before the 90 min / 3-compaction hard cap; land repo-governance/script fixes separately on a clean tree rather than mixing them into a long feature wave.
- **Mandatory gates**: Pass `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve` (`REPO_RULES=PASS`) and `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve` (`AUDIT=PASS POW=PASS`). Use Tier 1 incremental verification by default; run Tier 2 (3-stage `stage1 == stage2 == stage3`) every 5 waves or on ABI/allocator/`<Store>` overhauls.
- **Commit, handoff, relay**: Overwrite [docs/自举执行计划/HANDOFF.md](docs/自举执行计划/HANDOFF.md), commit with an ASCII English conventional commit message (no `Wave NNN` / `wave *`, never `--no-verify`), push, confirm clean `git status` and zero `--serve` processes, then run `python3 skills/codex-executor/scripts/relay_goal_session.py` and stop immediately on `RELAY_STATUS=ok`.
- **Historical docs**: Never delete archived original documents under `docs/` without explicit user instruction.
