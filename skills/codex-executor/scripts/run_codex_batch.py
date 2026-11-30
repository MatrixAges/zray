#!/usr/bin/env python3
"""
Local zero-token batch launcher & watchdog for skills/codex-executor/scripts/run_codex.sh.

Purpose:
- Run 1..4 Codex workers in a SINGLE background command so the Orchestrator LLM is woken
  ONCE when the whole batch finishes (or immediately if a worker genuinely stalls), instead
  of 4 staggered wakeups + repeated 10-15 minute `schedule` polls on an expired KV cache.
- Monitor child PIDs, events.jsonl activity, and active descendant build/test CPU locally
  at zero LLM token cost.
- Emit a compact, token-efficient summary table to stdout on completion.

Examples:
  # Solo closeout (1 worker) with 25m stall guard & 90m hard cap:
  python3 skills/codex-executor/scripts/run_codex_batch.py \
    --workdir /path/to/repo --stall-sec 1500 --max-sec 5400 \
    --job 'topic=w135-close,prompt=/tmp/w135_close.md'

  # Parallel wave (up to 4 workers) from --job flags (repeatable) or --spec JSON:
  python3 skills/codex-executor/scripts/run_codex_batch.py \
    --workdir /path/to/repo --stall-sec 900 --max-sec 2700 \
    --job 'topic=w135-a,prompt=/tmp/a.md,owns=packages/genz/src/foo:packages/genz/src/bar' \
    --job 'topic=w135-b,prompt=/tmp/b.md,owns=packages/compiler/src/baz' \
    --job 'topic=w135-research,prompt=/tmp/r.md,research=1'

  # Spec JSON file format:
  # [
  #   {"topic": "w135-a", "prompt": "/tmp/a.md", "owns": ["packages/genz/src/foo"]},
  #   {"topic": "w135-b", "prompt": "/tmp/b.md", "owns": ["packages/compiler/src/bar"], "new_session": true}
  # ]
"""

import argparse
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path


SCRIPT_DIR = Path(__file__).resolve().parent
RUN_CODEX_SH = SCRIPT_DIR / "run_codex.sh"
LOCK_DIR = Path(os.environ.get("CODEX_EXECUTOR_LOCK_DIR", os.path.expanduser("~/.cache/codex-executor/locks")))


def parse_job_kv(spec: str) -> dict:
    job = {"owns": [], "extra_configs": []}
    for part in spec.split(","):
        part = part.strip()
        if not part:
            continue
        if "=" not in part:
            raise ValueError(f"Invalid --job segment (expected key=val): {part!r}")
        k, v = part.split("=", 1)
        k = k.strip()
        v = v.strip()
        if k == "owns":
            job["owns"].extend([p for p in v.split(":") if p])
        elif k in ("new_session", "research", "ephemeral", "skip_git_check"):
            job[k] = v.lower() in ("1", "true", "yes")
        elif k == "extra_config":
            job["extra_configs"].append(v)
        else:
            job[k] = v
    if not job.get("prompt"):
        raise ValueError(f"Job missing prompt=<file>: {spec!r}")
    return job


def load_jobs(args) -> list[dict]:
    jobs = []
    if args.spec:
        with open(args.spec, "r", encoding="utf-8") as f:
            raw = json.load(f)
        if not isinstance(raw, list):
            raise ValueError("--spec JSON must be a list of job objects")
        for item in raw:
            if not isinstance(item, dict) or not item.get("prompt"):
                raise ValueError(f"Invalid job object in --spec: {item!r}")
            item.setdefault("owns", [])
            item.setdefault("extra_configs", [])
            jobs.append(item)
    for js in args.job or []:
        jobs.append(parse_job_kv(js))
    if not jobs:
        raise ValueError("Provide at least one --job or --spec")
    if len(jobs) > 4:
        raise ValueError(f"At most 4 concurrent jobs allowed (got {len(jobs)})")
    for j in jobs:
        if not os.path.isfile(j["prompt"]):
            raise ValueError(f"Prompt file not found: {j['prompt']}")
    return jobs


def descendant_pids(root_pid: int) -> list[int]:
    """Return all live descendant PIDs of root_pid (macOS / POSIX ps)."""
    try:
        out = subprocess.check_output(
            ["ps", "-axo", "pid=,ppid="], text=True, stderr=subprocess.DEVNULL
        )
    except Exception:
        return []
    children: dict[int, list[int]] = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) != 2:
            continue
        try:
            pid, ppid = int(parts[0]), int(parts[1])
        except ValueError:
            continue
        children.setdefault(ppid, []).append(pid)
    res = []
    stack = list(children.get(root_pid, []))
    while stack:
        p = stack.pop()
        res.append(p)
        stack.extend(children.get(p, []))
    return res


def has_active_build_or_cpu(root_pid: int) -> tuple[bool, str]:
    """Check if descendants include active compiler/test commands or measurable CPU."""
    pids = descendant_pids(root_pid)
    if not pids:
        return False, ""
    try:
        out = subprocess.check_output(
            ["ps", "-p", ",".join(str(p) for p in pids), "-o", "pid=,pcpu=,comm=,args="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except Exception:
        return False, ""
    active_hints = []
    for line in out.splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(None, 3)
        if len(parts) < 3:
            continue
        try:
            pcpu = float(parts[1])
        except ValueError:
            pcpu = 0.0
        comm = parts[2]
        cmd_args = parts[3] if len(parts) > 3 else comm
        if any(tok in cmd_args for tok in ("zig ", "/zig", "zxc", "llvm", "ld.lld")):
            active_hints.append(f"{comm}({pcpu:.0f}%)")
        elif pcpu >= 5.0 and "codex-code-mode-host" not in cmd_args:
            active_hints.append(f"{comm}({pcpu:.0f}%)")
    return bool(active_hints), ",".join(active_hints[:3])


def kill_process_tree(proc: subprocess.Popen) -> None:
    pids = descendant_pids(proc.pid)
    try:
        proc.terminate()
    except OSError:
        pass
    for p in reversed(pids):
        try:
            os.kill(p, signal.SIGTERM)
        except OSError:
            pass
    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return
        time.sleep(0.2)
    try:
        proc.kill()
    except OSError:
        pass
    for p in reversed(pids):
        try:
            os.kill(p, signal.SIGKILL)
        except OSError:
            pass


def extract_outcome(last_msg_path: str) -> tuple[str, str]:
    if not last_msg_path or not os.path.isfile(last_msg_path):
        return "-", "(no last_message)"
    try:
        text = Path(last_msg_path).read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return "-", "(unreadable last_message)"
    if not text:
        return "-", "(empty last_message)"
    outcome = "-"
    summary = ""
    m_out = re.search(r"(?m)^OUTCOME:\s*(.+)$", text)
    if m_out:
        outcome = m_out.group(1).strip()
    m_sum = re.search(r"(?m)^SUMMARY:\s*(.+)$", text)
    if m_sum:
        summary = m_sum.group(1).strip()
    if not summary:
        # fallback to last non-empty non-fence line
        lines = [ln.strip() for ln in text.splitlines() if ln.strip() and not ln.strip().startswith("```")]
        summary = lines[-1] if lines else ""
    if len(summary) > 160:
        summary = summary[:157] + "..."
    return outcome, summary


def find_slot_events(topic: str, started_after: float) -> tuple[str, int, float | None]:
    """Locate active slot lock for this topic to inspect events.jsonl idle time."""
    if not LOCK_DIR.is_dir():
        return "", 0, None
    for slot in range(1, 5):
        lp = LOCK_DIR / f"slot-{slot}.lock"
        if not lp.is_file():
            continue
        try:
            raw = lp.read_text(encoding="utf-8", errors="replace").strip()
            if not raw:
                continue
            meta = json.loads(raw)
        except Exception:
            continue
        if topic and meta.get("topic") != topic:
            continue
        ef = meta.get("events_file") or ""
        if ef and os.path.isfile(ef):
            try:
                st = os.stat(ef)
                if st.st_mtime >= started_after - 5:
                    return ef, st.st_size, st.st_mtime
            except OSError:
                pass
    return "", 0, None


def build_cmd(job: dict, workdir: str) -> list[str]:
    cmd = ["bash", str(RUN_CODEX_SH), "-C", workdir, "--json-summary"]
    if job.get("topic"):
        cmd += ["-t", str(job["topic"])]
    if job.get("resume"):
        cmd += ["-r", str(job["resume"])]
    if job.get("new_session"):
        cmd.append("--new-session")
    if job.get("research"):
        cmd.append("--research")
    if job.get("model"):
        cmd += ["-m", str(job["model"])]
    if job.get("effort"):
        cmd += ["-e", str(job["effort"])]
    if job.get("service_tier"):
        cmd += ["--service-tier", str(job["service_tier"])]
    if job.get("ephemeral"):
        cmd.append("--ephemeral")
    if job.get("skip_git_check"):
        cmd.append("--skip-git-repo-check")
    for own in job.get("owns", []):
        cmd += ["--owns", str(own)]
    for cfg in job.get("extra_configs", []):
        cmd += ["--extra-config", str(cfg)]
    cmd += ["-p", str(job["prompt"])]
    return cmd


def check_serve_procs() -> int:
    try:
        out = subprocess.check_output(["pgrep", "-f", "[z]xc-bootstrap --serve"], text=True)
        return len([ln for ln in out.splitlines() if ln.strip()])
    except subprocess.CalledProcessError:
        return 0
    except Exception:
        return -1


def main() -> int:
    ap = argparse.ArgumentParser(description="Zero-token batch runner & local watchdog for run_codex.sh")
    ap.add_argument("-C", "--workdir", default=os.getcwd(), help="Repository working directory")
    ap.add_argument("--job", action="append", help="Job spec: topic=...,prompt=...,owns=a:b[,new_session=1][,research=1]")
    ap.add_argument("--spec", help="JSON file containing list of job objects")
    ap.add_argument("--poll-sec", type=int, default=30, help="Local watchdog poll interval in seconds (default: 30)")
    ap.add_argument("--stall-sec", type=int, default=1200, help="Kill worker after N seconds of zero events AND no active build/CPU (default: 1200)")
    ap.add_argument("--max-sec", type=int, default=5400, help="Hard batch wall-clock cap in seconds (default: 5400)")
    ap.add_argument("--stagger-sec", type=float, default=1.0, help="Delay between launching parallel workers to avoid lock contention (default: 1.0)")
    ap.add_argument("--json", action="store_true", help="Emit JSON batch report instead of compact table")
    args = ap.parse_args()

    workdir = os.path.realpath(args.workdir)
    try:
        jobs = load_jobs(args)
    except ValueError as exc:
        sys.stderr.write(f"ERROR: {exc}\n")
        return 2

    batch_dir = Path(tempfile.mkdtemp(prefix="codex-batch-", dir="/tmp"))
    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"

    workers = []
    batch_start = time.monotonic()
    wall_start = time.time()

    def _handle_sig(signum, _frame):
        for w in workers:
            if w["proc"].poll() is None:
                kill_process_tree(w["proc"])
        sys.exit(128 + signum)

    signal.signal(signal.SIGTERM, _handle_sig)
    signal.signal(signal.SIGINT, _handle_sig)

    for idx, job in enumerate(jobs):
        if idx > 0 and args.stagger_sec > 0:
            time.sleep(args.stagger_sec)
        topic = job.get("topic") or f"job-{idx+1}"
        out_path = batch_dir / f"{idx+1}-{re.sub(r'[^A-Za-z0-9_.-]', '_', topic)}.stdout"
        err_path = batch_dir / f"{idx+1}-{re.sub(r'[^A-Za-z0-9_.-]', '_', topic)}.stderr"
        out_f = open(out_path, "wb")
        err_f = open(err_path, "wb")
        cmd = build_cmd(job, workdir)
        proc = subprocess.Popen(cmd, cwd=workdir, stdout=out_f, stderr=err_f, env=env)
        workers.append({
            "index": idx + 1,
            "topic": topic,
            "job": job,
            "proc": proc,
            "out_f": out_f,
            "err_f": err_f,
            "out_path": str(out_path),
            "err_path": str(err_path),
            "started_mono": time.monotonic(),
            "last_activity_mono": time.monotonic(),
            "last_events_size": 0,
            "done": False,
            "rc": None,
            "killed_reason": None,
            "duration_sec": None,
        })

    # Local zero-token watchdog loop
    while True:
        all_done = True
        now_mono = time.monotonic()
        batch_elapsed = now_mono - batch_start

        for w in workers:
            if w["done"]:
                continue
            rc = w["proc"].poll()
            if rc is not None:
                w["done"] = True
                w["rc"] = rc
                w["duration_sec"] = round(now_mono - w["started_mono"], 1)
                w["out_f"].close()
                w["err_f"].close()
                continue

            all_done = False

            # Check hard batch timeout
            if batch_elapsed >= args.max_sec:
                w["killed_reason"] = f"max_sec_exceeded({args.max_sec}s)"
                kill_process_tree(w["proc"])
                w["done"] = True
                w["rc"] = 124
                w["duration_sec"] = round(now_mono - w["started_mono"], 1)
                w["out_f"].close()
                w["err_f"].close()
                continue

            # Check layered liveness: events.jsonl growth OR active build/CPU descendant
            _ef, esize, emtime = find_slot_events(w["topic"], wall_start)
            if esize > w["last_events_size"]:
                w["last_events_size"] = esize
                w["last_activity_mono"] = now_mono
            elif emtime is not None and (time.time() - emtime) < args.poll_sec * 2:
                w["last_activity_mono"] = now_mono
            else:
                active_cpu, _hint = has_active_build_or_cpu(w["proc"].pid)
                if active_cpu:
                    w["last_activity_mono"] = now_mono

            idle_sec = now_mono - w["last_activity_mono"]
            if idle_sec >= args.stall_sec:
                w["killed_reason"] = f"stalled_no_events_or_cpu({int(idle_sec)}s)"
                kill_process_tree(w["proc"])
                w["done"] = True
                w["rc"] = 124
                w["duration_sec"] = round(now_mono - w["started_mono"], 1)
                w["out_f"].close()
                w["err_f"].close()

        if all_done:
            break
        time.sleep(max(5, args.poll_sec))

    # Build compact results
    results = []
    any_fail = False
    for w in workers:
        receipt = None
        try:
            raw_out = Path(w["out_path"]).read_text(encoding="utf-8", errors="replace").strip()
            if raw_out:
                receipt = json.loads(raw_out)
        except Exception:
            receipt = None

        files = (receipt or {}).get("files") or {}
        last_msg_file = files.get("last_message_file") or ""
        receipt_file = files.get("receipt_file") or ""
        outcome, summary = extract_outcome(last_msg_file)
        usage = (receipt or {}).get("usage") or {}
        status = (receipt or {}).get("status") or ("ok" if w["rc"] == 0 else "failed")
        if w["killed_reason"]:
            status = "killed"
            summary = w["killed_reason"]
        elif w["rc"] != 0 and not receipt:
            err_tail = ""
            try:
                err_lines = Path(w["err_path"]).read_text(encoding="utf-8", errors="replace").strip().splitlines()
                err_tail = err_lines[-1][:140] if err_lines else ""
            except OSError:
                pass
            if err_tail:
                summary = err_tail

        if w["rc"] != 0 or outcome.lower() in ("failed", "blocked"):
            any_fail = True

        results.append({
            "topic": w["topic"],
            "status": status,
            "rc": w["rc"],
            "duration_sec": (receipt or {}).get("duration_sec") or w["duration_sec"],
            "session_mode": (receipt or {}).get("session_mode") or "-",
            "session_id": (receipt or {}).get("session_id") or "-",
            "outcome": outcome,
            "summary": summary,
            "usage": {
                "in": usage.get("input_tokens", 0),
                "cached": usage.get("cached_input_tokens", 0),
                "out": usage.get("output_tokens", 0),
            },
            "receipt_file": receipt_file,
            "last_message_file": last_msg_file,
            "stderr_file": files.get("stderr_file") or w["err_path"],
        })

    serve_procs = check_serve_procs()
    batch_duration = round(time.monotonic() - batch_start, 1)

    if args.json:
        print(json.dumps({
            "batch_status": "failed" if any_fail else "ok",
            "batch_duration_sec": batch_duration,
            "serve_procs": serve_procs,
            "workers": results,
        }, indent=2, ensure_ascii=False))
    else:
        print(f"BATCH_STATUS={'failed' if any_fail else 'ok'} WORKERS={len(results)} DURATION={batch_duration}s SERVE_PROCS={serve_procs}")
        for r in results:
            u = r["usage"]
            print(
                f"- {r['topic']} | {r['status']}(rc={r['rc']}) | {r['duration_sec']}s | "
                f"mode={r['session_mode']} | out={r['outcome']} | "
                f"tok(in={u['in']},cached={u['cached']},out={u['out']})"
            )
            print(f"  summary: {r['summary']}")
            if r["last_message_file"]:
                print(f"  files: msg={r['last_message_file']} receipt={r['receipt_file']}")
            elif r["stderr_file"]:
                print(f"  stderr: {r['stderr_file']}")

    return 1 if any_fail else 0


if __name__ == "__main__":
    sys.exit(main())
