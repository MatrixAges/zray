---
name: codex-executor
description: >-
    Delegate implementation, refactoring, debugging, or verification tasks to the
    local OpenAI codex-cli executor (running non-interactively with --yolo,
    gpt-6.2-sol, high reasoning effort, and default service tier by default; or
    gpt-6.2-astra with high effort strictly for high-order thinking/research
    tasks) while Antigravity acts as the
    orchestrator. Supports up to 6 concurrent executor sessions and limited
    same-topic session reuse (at most 1 resume per session, auto-rotating after
    that to avoid long-context token bloat). Use when the user asks to invoke
    local Codex as an executor, run codex-cli tasks, schedule up to 6 parallel
    workers, or iterate on Codex sessions via bounded resume.
---

# Codex Executor (Orchestrator Mode)

Delegate autonomous execution to local `codex-cli` workers while you act as the
orchestrator owning decomposition, ownership boundaries, wave scheduling,
independent verification, and completion accounting.

## Outcome & Role Boundary

- **Orchestrator (Main Session — Antigravity)**: sets high-level direction, plans
  task waves (2–4 orthogonal, cleanly attributable tracks for multi-subsystem
  remediation waves), enforces disjoint file ownership, **completes read-only
  investigation (or a dedicated `research` / `--research` pass) and locks down
  concrete design decisions + step-by-step execution plans BEFORE dispatching
  any `gpt-6.2-sol` execution worker**, dispatches concurrent Codex
  coding/rework workers (up to `CODEX_CONCURRENT` = 6), monitors layered
  liveness (`<= 15m` checkpoints), performs independent compliance audit, **and
  directly executes all wave closeouts** (manifest/build wiring integration,
  static/lint checks, incremental or Tier 2 builds/tests, 3-stage bootstraps,
  parity checks, cold benchmarks, artifact cleanup & `.cleanup-keep`, wave doc
  updates, `HANDOFF.md`, Git commit/push, and `relay_goal_session.py`). **NEVER
  delegate wave closeout (`wNNN-closeout`) to Codex workers.** During closeout,
  respect the **Orchestrator solo-edit circuit breaker**: allow at most `<= 8`
  direct `edit_file`/`write_file` source edits, `<= 3` `bootstrap-stage`
  retries, and `<= 15m` solo debugging; if multi-file rework is needed or 2
  rebuilds fail to converge, dispatch scoped rework back to Codex workers
  instead of looping solo. Also enforce the **180-minute / 6-compaction hard
  wave ceiling** (never raise goalposts or launch open-ended micro-tuning once
  core deliverables pass).
- **Worker (Codex — Scoped Coding & Rework Mode)**: routine `gpt-6.2-sol`
  workers are strictly execution-only — they execute the Orchestrator's fixed
  design decisions and step-by-step execution plan for assigned self-hosting
  migrations, refactorings, and targeted bugfixes/rework inside `WORKDIR`
  (strictly within declared `--owns`, escalating `OUTCOME: blocked` instead of
  inventing designs when plan assumptions do not hold; `--research` /
  `gpt-6.2-astra` research tasks are exempt) plus pre-exit static checks
  (`zig ast-check`, per-file `zxc fmt --write`, `zxc lint`, `git diff --check`),
  and reports an explicit structured outcome. Workers must set
  `export ZXC_RESIDENT_GENERATOR=0` on compiler/build commands and must never
  leave persistent daemons, watchers, or orphaned background jobs running.
  Heavy closeout, 3-stage self-compilation, benchmarks, cleanup, and wave
  documentation remain the Orchestrator's direct responsibility.
- **Done gate & Self-Hosting Compliance Audit**: end your turn only when
  every dispatched task has an explicit outcome (`succeeded` / `failed` /
  `blocked`), independent verification evidence, and an explicit
  **self-hosting compliance audit** passed. **Never trust a worker's prose
  `OUTCOME`**: after every wave, inspect `git diff --numstat` and sample
  `.zig`/`.rx`/`.zx` diffs to verify `MAX_SINGLE_ZIG_NET_ADD <= 50` (per
  retained non-test `.zig`), `SEED_ZIG_NET <= 0`, significant negative
  `TOTAL_ZIG_NET`, zero Zig→Zig copy-paste merging, zero bidirectional Zig Store
  interpreter bloat, zero fake RX-wrapping-giant-ZX patterns, and zero new
  governance escapes. Whenever any violation is found, reject merging and send
  a concrete **corrected prompt** naming the violating files/metrics/root
  fixes back to the Codex worker (respecting max `1` reuse per session,
  rotating when capped) until re-audit passes 100%.

## Defaults & Hard Constraints

- **Default command**: `codex exec --yolo -m gpt-6.2-sol -c 'model_reasoning_effort="high"' -c 'service_tier="<CODEX_SPEED_TIER>"' --disable sleep_tool --disable goals --disable multi_agent --disable multi_agent_v2` (both `CODEX_SPEED_TIER` and `CODEX_CONCURRENT` are read automatically from `AGENTS.md`; currently `ultrafast` and `6`)
- **Model tiering & token budget**:
    - **Default (`gpt-6.2-sol`, `high`, `CODEX_SPEED_TIER` from `AGENTS.md`, currently `ultrafast`)**: mandatory default for all
      routine implementation, bulk refactoring, migration, debugging, builds,
      tests, cleanup, and wave docs.
    - **High-order research only (`gpt-6.2-astra`, `high`, `service_tier="default"`,
      via `--research` or `-m gpt-6.2-astra`)**: permitted **only** for
      high-order thinking / deep research tasks (complex architecture or
      compiler/type-system design, stubborn root-cause analysis after standard
      attempts stall, algorithm/paper synthesis and optimization strategy).
      **Codex built-in `multi_agent` and `multi_agent_v2` are unconditionally disabled for ALL models** (`gpt-6.2-sol`, `gpt-6.2-astra`, or any custom `-m`) — workers must NEVER spawn built-in Codex subagents; research tasks run single-agent and implementation is dispatched externally to `gpt-6.2-sol` workers by the Orchestrator.
      **Forbidden** for routine coding, mechanical refactors, boilerplate, or
      standard verification because it consumes significantly more tokens; always
      reuse its `-t <topic>` session and keep briefs tightly scoped.
- **Wrapper & shared rulebook**: [run_codex.sh](./scripts/run_codex.sh), [ORCHESTRATOR.md](./ORCHESTRATOR.md), and [RULES.md](./RULES.md). Always keep task briefs concise: reference `skills/codex-executor/RULES.md` by path instead of repeating shared boilerplate (parallel/solo gates, `ZXC_RESIDENT_GENERATOR=0`, repo gotchas, 7-step closeout checklist, `OUTCOME` format) in every prompt.
- **Concurrency cap**: read automatically from `CODEX_CONCURRENT` in `AGENTS.md` (currently **6 concurrent executor sessions**),
  enforced via slot/topic/session/ownership `flock` locks.
- **Full-delegation safety redlines (no leaked daemons / infinite waits / no concurrent heavy runs)**:
  Codex workers are authorized to run `zig build`, full test suites
  (`zig build test`, `test-verification`), 3-stage bootstraps, and benchmarks,
  provided they always set `export ZXC_RESIDENT_GENERATOR=0`, bound smoke/debug
  probes cleanly (`<= 30s` hard timeout on `lldb`/`sample`/`dtrace`/`xctrace`;
  never run `sample` on `-fstrip` binaries or unguarded `lldb --batch` on macOS),
  and never leave persistent daemons, dev servers, file
  watchers, `&`/`nohup` orphan jobs, infinite `sleep`/polling loops, or nested
  background subagents running. **No concurrent full builds/tests**: during a
  parallel coding wave (2–6 concurrent workers), workers MUST NOT run full builds
  (`zig build`, `bootstrap-stage`), full test suites (`zig build test`,
  `test-verification`), 3-stage bootstraps, or benchmarks simultaneously—concurrent
  workers only edit code and run fast narrow static checks (`zig ast-check`,
  `zxc fmt --check`, `zxc lint`, `git diff --check`). All full builds, full
  test suites, 3-stage bootstraps, and cold benchmarks MUST execute **solo (single
  active slot)** only after all concurrent workers complete, supervised by
  Orchestrator `<= 15m` checkpoints. `run_codex.sh` disables `sleep_tool`,
  `goals`, `multi_agent`, and `multi_agent_v2` at the CLI level and injects
  this policy on new sessions.
- **No `--worktree`**: creating Git worktrees or passing `--worktree` is
  **forbidden** (rejected with exit code `2`). Workers operate directly in
  `WORKDIR` under disjoint `--owns` scopes.
- **Flag discipline**: always `--yolo` (single-dash `-yolo` fails) and always
  non-interactive `codex exec` (never interactive TUI).
- **Keep updated**: `codex --version` / `npm install -g @openai/codex@latest`.

## Session Reuse & Quota Conservation

**Use bounded same-topic session reuse (`-t <topic>`, max `1` resume per session)** to balance prompt-cache (`cached_input_tokens`) savings against long-context token bloat:

1. Check `--list-sessions -C <workdir>` before creating a new topic.
2. Pass `-t <slug>` on every call; `run_codex.sh` stores `(workdir, topic) -> {session_id, reuse_count}` in `~/.cache/codex-executor/sessions.json`.
3. **Max 1 reuse per session (`MAX_SESSION_REUSE=1`, overridable via `CODEX_EXECUTOR_MAX_REUSE`)**: each fresh session allows at most **1** `resume` (2 turns total per session). Once `reuse_count >= MAX_SESSION_REUSE`, the next `-t <slug>` call automatically rotates to a brand-new session (`SESSION_ROTATED=yes`, resetting `reuse_count` to `0`) so context never grows unboundedly across multi-pass waves; pass `--new-session` or `--forget-topic <slug>` anytime to rotate earlier.
4. Send concise **delta prompts** on resume (`reuse_count == 0`), and when rotating to a fresh session (Pass 3+ or multi-retry closeout), pass a short fresh-start summary of remaining targets rather than repeating stale history.
5. Verify cache & rotation via `SESSION_MODE`, `SESSION_ROTATED`, `USAGE=in=... cached=... out=...`, and `RECEIPT_FILE`.
6. Never use `--ephemeral` for normal tasks (cannot be resumed).
7. **Post-settlement accounting** (choose one when a workstream settles):
    - **Reuse** the same `-t <topic>` for 1 immediate follow-up step (`reuse_count` `0 -> 1`).
    - **Rotate** cleanly via automatic rotation, `--new-session`, or `--forget-topic` once a session has already been resumed once.
    - **Forget** via `--forget-topic <topic>` once the workstream is completely done.

## Task-Spec & Worker-Outcome Contracts

Every initial task brief references [RULES.md](./RULES.md) by path so shared boilerplate is never repeated. For all routine `gpt-6.2-sol` execution tasks (**`--research` / `gpt-6.2-astra` research tasks are exempt** from fixed implementation plans), Orchestrator MUST complete codebase investigation and design decisions BEFORE dispatch and include all 6 items in `/tmp/brief.md`:

1. **Rulebook**: `Follow skills/codex-executor/RULES.md` (never paste shared boilerplate inline).
2. **Goal, Done Criteria & Ownership**: exact `--owns <path>`, concrete deliverables, and objective completion criteria.
3. **Fixed Design Decisions**: data structures, type/function signatures, module boundaries, ownership/zero-copy constraints, and edge-case handling — all locked by Orchestrator upfront (never left for `gpt-6.2-sol` to research or invent).
4. **Step-by-Step Execution Plan**: ordered edits naming exact file paths, symbols/functions/structs, and concrete changes to make/add/delete.
5. **Scope Boundaries, Non-Goals & Pitfalls**: untouched paths, forbidden escapes, and task-specific gotchas found during pre-dispatch research.
6. **Verification & Escalation**: exact pre-exit static/test commands and the hard escalation rule ("if actual code contradicts plan assumptions or hits an unforeseen design conflict, stop and report `OUTCOME: blocked` with concrete evidence instead of improvising a new architecture").

Standard `OUTCOME / SUMMARY / FILES_MODIFIED / VERIFICATION / BLOCKERS` return formatting is defined in [RULES.md](./RULES.md).

## Canonical Wave Loop (Individual Per-Task `run_codex.sh`, Up to `CODEX_CONCURRENT` Sessions)

1. **Pre-flight**: inspect `--list-sessions -C <workdir>` and `--list-active`.
2. **Dispatch independent workers individually in parallel with substantial per-worker scope**:
   Assign each Codex worker a **substantive, full-subsystem or whole-feature workload** (e.g., an entire package's store retirement, a full architecture/compiler subsystem such as `P1` 5-array IR, `A3` subsystem facades, `A4` single-track seed removal, or 15–30+ cohesive files per worker — **never** over-fragment cohesive tasks into tiny 3–5 file slices). Launch 1–`CODEX_CONCURRENT` (read from `AGENTS.md`, currently `6`) independent tasks as separate background `run_command` calls using distinct `-t <topic>` and strictly disjoint `--owns <path>` flags (`WaitMsBeforeAsync: 5000`, `NotificationTimeoutSeconds: 600`–`900`):
    ```bash
    skills/codex-executor/scripts/run_codex.sh \
      -C /path/to/repo -t worker-a --owns src/auth -p /tmp/brief_a.md
    ```
    End your turn to wait reactively for completion notifications; never poll in a tight loop or set 10–15m `schedule` timers. Backfill freed slots one by one if queued follow-up tasks exist and their `--owns` paths are uncontended.
3. **Checkpoint on timeout**: a timeout is a checkpoint, not proof of failure.
   Inspect `manage_task(status)` + `run_codex.sh --list-active` +
   `run_codex.sh --inspect <slot>` before deciding to wait, kill, or resume.
   Never launch a duplicate editor on the same files while a slot is active.
4. **Self-Hosting Compliance & Proof-of-Work Release Gate (不达标不放行)**: run the
   persistent compact auditor instead of pasting inline `python3 -c` snippets:
    ```bash
    # Mid-wave progress check (shows live POW progress without blocking mid-wave):
    python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --check-serve

    # Mandatory pre-closeout & pre-commit release gate (MUST return AUDIT=PASS POW=PASS):
    python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve
    ```
    `--wave-gate` enforces the 4 architecture anti-regression hard blocks
    (`commit_fn <= 0`, `compiler`/`genz` `.store.rx <= 0`, `op_switch <= 0`,
    `entries.zig <= 0`), `MAX_SINGLE <= +50` (with monolith exemption),
    `SEED_NET <= 0`, zero new escapes, `unref=0`,
    **`PROD_ZIG_NET <= -1000`**, and **whole-file retirement (`DELETED_PROD_ZIG >= 2`,
    exempt only for monolith assault `PROD_ZIG_NET <= -1800`)**
    (compact pure RX/ZX absorption and substantive deliverables are evaluated directly
    rather than an `EFF_RX_ZX` line floor). Prioritise whole-file `.zig` retirement
    per worker task instead of peeling 20 lines across 60 files. If any gate fails
    or compile errors appear (and exceed the Orchestrator's tiny-glue budget of
    `<= 8` direct edits / `<= 3` rebuilds / `<= 15m` debug), dispatch a targeted
    Codex rework task (respecting max 1 reuse per session) until `--wave-gate`
    passes 100%, then run Orchestrator closeout (`wNNN` verification, docs, cleanup).
5. **Fixed 1-Wave `/goal` Session Relay (`HANDOFF.md`) with 180m / 6-Compaction Ceiling**:
   target 45–60 min per wave, hard cap **180 min or 6 compactions** (once reached
   with core correctness passing, stop adding scope/micro-tuning and close out).
   After committing and pushing the wave (overwriting `docs/自举执行计划/HANDOFF.md`,
   clean git working tree, 0 unpushed commits, 0 active Codex slots, 0 `--serve`
   processes), launch a fresh `/goal` relay session and immediately stop the
   current session:
    ```bash
    python3 skills/codex-executor/scripts/relay_goal_session.py
    ```
    Once `RELAY_STATUS=ok` prints the verified `NEW_CONVERSATION_ID`, end the current
    session without dispatching a 2nd wave or scheduling timers.

## Quick Command Reference

```bash
S=skills/codex-executor/scripts/run_codex.sh
A=skills/codex-executor/scripts/audit_wave.py
R=skills/codex-executor/scripts/relay_goal_session.py

# Pre-flight discovery
"$S" --list-sessions -C /path/to/repo
"$S" --list-active [--json]

# Individual worker dispatch or auto-resume with ownership guard (default gpt-6.2-sol, high, default tier)
"$S" -C /path/to/repo -t auth-fix --owns src/auth -p /tmp/brief.md

# Compact wave compliance audit (replaces inline python3 -c)
python3 "$A" --base HEAD --check-serve
python3 "$A" --base HEAD --wave-gate --check-serve

# Fixed 1-wave /goal session relay (clean repo & 0 active slots required)
python3 "$R"

# High-order thinking / deep research ONLY (gpt-6.2-astra, high, default tier — high token cost)
"$S" -C /path/to/repo -t arch-research --research -p /tmp/research_brief.md

# Delta resume via stdin
"$S" -C /path/to/repo -t auth-fix --owns src/auth <<'EOF'
Test foo_test failed with <error>. Fix and re-run zig build test.
EOF

# Inspect live slot (1-6) or completed RUN_DIR
"$S" --inspect 1
"$S" --inspect /tmp/codex-executor-runs/20261127-120000-12345 [--json]

# Rotate bloated context / clean up finished topic / explicit resume
"$S" -C /path/to/repo -t auth-fix --new-session -p /tmp/brief.md
"$S" -C /path/to/repo --forget-topic auth-fix
"$S" -C /path/to/repo -r "<SESSION_ID>" -p /tmp/followup.md
```

## Conditional References

Read the matching reference only when needed:

| When you need...                                                                               | Reference                                                                    |
| ---------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------- |
| DAG wave decomposition, shared-file handling, review ownership, prompt templates               | [references/wave-scheduling.md](./references/wave-scheduling.md)             |
| Layered liveness (`--list-active`/`--inspect`), timeout checkpoints, 3-failure circuit breaker | [references/recovery-and-liveness.md](./references/recovery-and-liveness.md) |
