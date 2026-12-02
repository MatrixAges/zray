---
name: codex-executor
description: >-
    Delegate implementation, refactoring, debugging, or verification tasks to the
    local OpenAI codex-cli executor (running non-interactively with --yolo,
    gpt-6.2-sol, high reasoning effort, and default service tier by default; or
    gpt-6.2-astra with high effort strictly for high-order thinking/research
    tasks) while Antigravity acts as the
    orchestrator. Supports up to 4 concurrent executor sessions and limited
    same-topic session reuse (at most 1 resume per session, auto-rotating after
    that to avoid long-context token bloat). Use when the user asks to invoke
    local Codex as an executor, run codex-cli tasks, schedule up to 4 parallel
    workers, or iterate on Codex sessions via bounded resume.
---

# Codex Executor (Orchestrator Mode)

Delegate autonomous execution to local `codex-cli` workers while you act as the
orchestrator owning decomposition, ownership boundaries, wave scheduling,
independent verification, and completion accounting.

## Outcome & Role Boundary

- **Orchestrator (Main Session — Antigravity)**: sets high-level direction, plans
  task waves, enforces disjoint file ownership, dispatches concurrent Codex
  coding/rework workers (up to `CODEX_CONCURRENT` = 6), monitors layered
  liveness (`<= 15m` checkpoints), performs independent compliance audit, **and
  directly executes all wave closeouts** (manifest/build wiring integration,
  static/lint checks, incremental or Tier 2 builds/tests, 3-stage bootstraps,
  parity checks, cold benchmarks, artifact cleanup & `.cleanup-keep`, wave doc
  updates, `HANDOFF.md`, Git commit/push, and `relay_goal_session.py`). **NEVER
  delegate wave closeout (`wNNN-closeout`) to Codex workers.**
- **Worker (Codex — Scoped Coding & Rework Mode)**: executes assigned
  self-hosting migrations, refactorings, and targeted bugfixes/rework inside
  `WORKDIR` (strictly within declared `--owns`) plus pre-exit static checks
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

- **Default command**: `codex exec --yolo -m gpt-6.2-sol -c 'model_reasoning_effort="high"' -c 'service_tier="<CODEX_SPEED_TIER>"' --disable sleep_tool --disable goals --disable multi_agent --disable multi_agent_v2` (both `CODEX_SPEED_TIER` and `CODEX_CONCURRENT` are read automatically from `AGENTS.md`; currently `default` and `6`)
- **Model tiering & token budget**:
    - **Default (`gpt-6.2-sol`, `high`, `CODEX_SPEED_TIER` from `AGENTS.md`, currently `default`)**: mandatory default for all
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
- **Wrapper & shared rulebook**: [run_codex.sh](./scripts/run_codex.sh), [run_codex_batch.py](./scripts/run_codex_batch.py), [ORCHESTRATOR.md](./ORCHESTRATOR.md), and [RULES.md](./RULES.md). Always keep task briefs concise: reference `skills/codex-executor/RULES.md` by path instead of repeating shared boilerplate (parallel/solo gates, `ZXC_RESIDENT_GENERATOR=0`, repo gotchas, 7-step closeout checklist, `OUTCOME` format) in every prompt.
- **Concurrency cap**: read automatically from `CODEX_CONCURRENT` in `AGENTS.md` (currently **6 concurrent executor sessions**),
  enforced via slot/topic/session/ownership `flock` locks.
- **Full-delegation safety redlines (no leaked daemons / infinite waits / no concurrent heavy runs)**:
  Codex workers are authorized to run `zig build`, full test suites
  (`zig build test`, `test-verification`), 3-stage bootstraps, and benchmarks,
  provided they always set `export ZXC_RESIDENT_GENERATOR=0`, bound smoke/debug
  probes cleanly, and never leave persistent daemons, dev servers, file
  watchers, `&`/`nohup` orphan jobs, infinite `sleep`/polling loops, or nested
  background subagents running. **No concurrent full builds/tests**: during a
  parallel coding wave (2–4 concurrent workers), workers MUST NOT run full builds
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

Every initial task brief references [RULES.md](./RULES.md) by path and passes only the concise task-specific deltas:

1. **Rulebook**: `Follow skills/codex-executor/RULES.md` (never paste shared rules inline).
2. **Target / Ownership**: exact files or directories (`--owns <path>`).
3. **Change**: concrete task deliverable (or baseline SHA + wave `NNN` for standard solo closeout).
4. **Task-Specific Acceptance**: exact delta commands/checks beyond the standard rulebook.

Standard `OUTCOME / SUMMARY / FILES_MODIFIED / VERIFICATION / BLOCKERS` return formatting is defined in [RULES.md](./RULES.md).

## Canonical Wave Loop (Low-Token Batch Mode, Up to `CODEX_CONCURRENT` Sessions)

1. **Pre-flight**: inspect `--list-sessions -C <workdir>` and `--list-active`.
2. **Dispatch wave via `run_codex_batch.py` (preferred — dynamic queue, local watchdog, append-only `status.md`)**:
   Launch 1–24 queued tasks (default `--concurrency` reads `CODEX_CONCURRENT` from
   `AGENTS.md`, currently `6`, automatically backfilling freed slots as soon as any
   worker finishes without waiting for stragglers, while respecting topic and `--owns`
   disjointness) inside a **single** background `run_command` using
   [run_codex_batch.py](./scripts/run_codex_batch.py).
   **Upfront PoW task sizing (substantive workload + absolute floors)**: size the wave queue
   _before_ dispatching so the batch clears `EFF_RX_ZX >= +1500`, `PROD_ZIG_NET <= -1000`,
   and `DELETED_PROD_ZIG >= 2` with genuine self-hosting direction (evaluated on absolute
   deliverables and substantive progress by the Orchestrator rather than a rigid add/del
   ratio — neither padding lines nor under-delivering; typically **6–8 balanced disjoint tasks**
   saturating `CODEX_CONCURRENT` slots). Set
   `WaitMsBeforeAsync: 5000` and `NotificationTimeoutSeconds` to the batch ceiling
   (`2700` for parallel waves, `5400` for solo full closeout) — **do NOT set 10–15m
   `schedule` LLM polls**:
    ```bash
    # Option A: Event-driven append-only status.md queue (real-time delta notice, zero prefix break)
    python3 skills/codex-executor/scripts/run_codex_batch.py start \
      -C /path/to/repo --stall-sec 900 --max-sec 2700 \
      --status-md /tmp/wave138_queue.md \
      --job 'topic=worker-a,prompt=/tmp/brief_a.md,owns=src/auth:src/session' \
      --job 'topic=worker-b,prompt=/tmp/brief_b.md,owns=src/billing' \
      --job 'topic=worker-c,prompt=/tmp/brief_c.md,owns=src/cli' \
      --job 'topic=worker-d,prompt=/tmp/brief_d.md,owns=src/cache'

    # Background waiter (exits with 4-line tail notice + READ_LINES=L1-L2 on state change)
    # Use --on change (each completion/fail, coalesced 15s) or --on fail-or-done (min wakeups)
    python3 skills/codex-executor/scripts/run_codex_batch.py wait \
      --queue-dir /tmp/codex-q-... --after-seq 2 --on change --coalesce-sec 15

    # Dynamically append a follow-up/fix job while other slots keep running:
    python3 skills/codex-executor/scripts/run_codex_batch.py enqueue \
      --queue-dir /tmp/codex-q-... --job 'topic=worker-e,prompt=/tmp/brief_e.md,owns=src/lint'

    # Option B: Direct one-shot dynamic queue (1 wakeup when all finish; concurrency from AGENTS.md)
    python3 skills/codex-executor/scripts/run_codex_batch.py \
      -C /path/to/repo --stall-sec 900 --max-sec 2700 \
      --job 'topic=worker-a,prompt=/tmp/brief_a.md,owns=src/auth:src/session' \
      --job 'topic=worker-b,prompt=/tmp/brief_b.md,owns=src/billing'

    # Solo full-wave closeout (1 worker, 25m stall guard, 90m hard cap)
    python3 skills/codex-executor/scripts/run_codex_batch.py \
      -C /path/to/repo --stall-sec 1500 --max-sec 5400 \
      --job 'topic=wave-close,prompt=/tmp/close_brief.md'
    ```
    Only read `LAST_MESSAGE_FILE` or `RECEIPT_FILE` on demand when a worker fails or needs detail.
3. **Timeout / Stall Recovery**: if `run_codex_batch.py` reports a killed/failed worker
   (or a raw `run_codex.sh` call hits timeout), inspect `run_codex.sh --list-active`
   and `--inspect <slot|RUN_DIR>` before deciding to retry or resume. Never launch a
   duplicate editor on the same files while a slot is active.
4. **Self-Hosting Compliance & Proof-of-Work Release Gate (不达标不放行)**: run the
   persistent compact auditor instead of pasting inline `python3 -c` snippets:
    ```bash
    # Mid-wave progress check (shows live POW progress without blocking mid-wave):
    python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --check-serve

    # Mandatory pre-closeout & pre-commit release gate (MUST return AUDIT=PASS POW=PASS):
    python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve
    ```
    `--wave-gate` enforces `MAX_SINGLE <= +50`, `SEED_NET <= 0`, zero new escapes,
    **effective RX/ZX PoW floor (`EFF_RX_ZX >= +1500` net, `unref=0`)**,
    **`PROD_ZIG_NET <= -1000`**, and **whole-file retirement (`DELETED_PROD_ZIG >= 2`,
    exempt only for monolith assault `PROD_ZIG_NET <= -1800` & `EFF_RX_ZX >= +1500`)**
    (add/del ratio is observational only; the Orchestrator qualitatively verifies substantive
    workload and positive migration direction). Prioritise whole-file `.zig` retirement per worker
    jobs in `run_codex_batch.py` (`--concurrency 4`) instead of peeling 20 lines across
    60 files. If any gate fails or compile errors appear, **never let the Orchestrator
    hand-debug via dozens of `edit_file`/`zig build` turns** — dispatch/enqueue a focused
    Codex worker until `--wave-gate` passes 100%.
5. **Fixed 1-Wave `/goal` Session Relay (`HANDOFF.md`)**: after committing and pushing
   the wave (overwriting `docs/自举执行计划/HANDOFF.md`, clean git working tree, 0
   unpushed commits, 0 active Codex slots, 0 `--serve` processes), launch a fresh
   `/goal` relay session and immediately stop the current session:
    ```bash
    python3 skills/codex-executor/scripts/relay_goal_session.py
    ```
    Once `RELAY_STATUS=ok` prints the verified `NEW_CONVERSATION_ID`, end the current
    session without dispatching a 2nd wave or scheduling timers.

## Quick Command Reference

```bash
S=skills/codex-executor/scripts/run_codex.sh
B=skills/codex-executor/scripts/run_codex_batch.py
A=skills/codex-executor/scripts/audit_wave.py
R=skills/codex-executor/scripts/relay_goal_session.py

# Pre-flight discovery
"$S" --list-sessions -C /path/to/repo
"$S" --list-active [--json]

# Preferred: zero-token local watchdog batch (1-4 workers, compact summary)
python3 "$B" -C /path/to/repo --stall-sec 900 --max-sec 2700 \
  --job 'topic=w-a,prompt=/tmp/a.md,owns=packages/genz/src/foo' \
  --job 'topic=w-b,prompt=/tmp/b.md,owns=packages/compiler/src/bar'

# Compact wave compliance audit (replaces inline python3 -c)
python3 "$A" --base HEAD --check-serve

# Fixed 2-wave /goal session relay (clean repo & 0 active slots required)
python3 "$R" --waves "wave A + wave B" --next-hint "next subsystem"

# Single direct run or auto-resume (when interactive output is needed)
"$S" -C /path/to/repo -t auth-fix --owns src/auth -p /tmp/brief.md

# High-order thinking / deep research ONLY (gpt-6.2-astra, high, default tier — high token cost)
"$S" -C /path/to/repo -t arch-research --research -p /tmp/research_brief.md

# Inspect live slot (1-4) or completed RUN_DIR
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
