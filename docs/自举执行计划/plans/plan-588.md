# Plan 588 — `BT-9`: 5-Level `TestTier` Purity Auto-Classification, Verdict Cache & 1-Hop Incremental Test Routing

- **Target Todo**: `[x] BT-9` in [docs/todos_self_hosted.md](../../todos_self_hosted.md) (`docs/blood_as_teacher.md#L203-L214`)
- **Gate Mode**: `--wave-gate` (zero new syntax, zero `stage0` rebuild, `MAX_SINGLE <= 50` per non-test `.zig`, `SEED_NET <= 0`)
- **Pinned Stage0**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap`
- **Delegation Mode**: `CODEX_DELEGATION=off` — 3 built-in `self` subagents (`Gemini Hydrogen (High)`, `Workspace="inherit"`) on strictly disjoint `--owns` tracks.

## Shared Cross-Track Contracts

### 1. Compiler `compiler.project.test_tier` Zig API (`packages/compiler/src/zx/modules/test_tier.zig`, `<= 48` lines)

```zig
pub const ProviderBinding = struct { capability: []const u8, provider: []const u8 };
pub const Tier = enum { Pure, TargetPure, Sandboxed, HostEffectful, Uncacheable };
pub const Report = struct {
    tier: Tier,
    cacheable: bool,
    transitive_ir_digest: []const u8,
    provider_bindings_digest: []const u8,
    capabilities: []const []const u8,
    has_os: bool,
    has_state: bool,
    has_ffi: bool,
};
pub fn classify(
    allocator: std.mem.Allocator,
    backing: std.mem.Allocator,
    functions: ir.FunctionTable,
    table: ir.TypeTable,
    natives: ir.NativeModuleTable,
    program: *const ir.Program,
    roots: []const u32,
    provider_bindings: []const ProviderBinding,
    is_gateway: bool,
) zx.HostError!Report
```

Also:

- `packages/compiler/src/rx/analysis/module.zig` `Module.Contract`: `provider_bindings: []const @import("frontend").project.test_tier.ProviderBinding = &.{},`
- `packages/compiler/src/rx/analysis/project/mixed/cap_rewrite.zig`: populates `state.provider_bindings` for every `<Provider capability=... with=... />`.

### 2. CLI `zxc test` & `--json` Output Schema

- Command: `zxc test [path] [--project pkg.yaml] [--changed file ...] [--since ref] [--all-reaching] [--no-test-cache] [--classify-only] [--target triple] [--optimize debug|safe|fast|small] [--cache-dir dir] [--json]`
- JSON output schema:

```json
{
    "ok": true,
    "root": "...",
    "compiler_digest": "<64-hex>",
    "target": "<triple>",
    "optimize": "safe",
    "classify_only": false,
    "selected": [
        {
            "entry": "...",
            "tier": "Pure|TargetPure|Sandboxed|HostEffectful|Uncacheable",
            "cacheable": true,
            "cache_key": "<64-hex or empty>",
            "transitive_ir_digest": "<64-hex>",
            "provider_bindings_digest": "<64-hex>",
            "capabilities": ["..."],
            "has_os": false,
            "has_state": false,
            "has_ffi": false,
            "status": "pass|cached|fail|classified|compile_error",
            "exit_code": 0,
            "duration_ms": 0,
            "diagnostic": ""
        }
    ],
    "skipped": [{ "entry": "...", "reason": "not_in_1hop|not_reaching" }],
    "summary": { "total": 0, "selected": 0, "skipped": 0, "passed": 0, "cached": 0, "failed": 0 }
}
```

- `cache_key` rules:
    - `Pure`: BLAKE3 over `compiler_digest`, `opt_mode`, `transitive_ir_digest`, `provider_bindings_digest` (cross-target!)
    - `TargetPure` & `Sandboxed`: includes `target_triple`
    - `HostEffectful` & `Uncacheable`: empty string `""`, NEVER cached on disk.

## Parallel Disjoint Tracks

- [x] **Track 588A — Compiler 5-Level `TestTier` Classifier & Canonical IR/Provider Digest**
    - `--owns`: `packages/compiler/src/rx/analysis/context/test_tier`, `packages/compiler/src/zx/modules/test_tier.zig`, `packages/compiler/src/zx/modules/project.zig`, `packages/compiler/src/zx/modules/facade`, `packages/compiler/src/rx/analysis/module.zig`, `packages/compiler/src/rx/analysis/project/mixed/state.zig`, `packages/compiler/src/rx/analysis/project/mixed/cap_rewrite.zig`, `packages/compiler/src/rx/analysis/project/mixed.zig`
- [x] **Track 588B — CLI `zxc test` Pure ZX/RX Engine, Verdict Cache, 1-Hop Router & Thin Zig Dispatch**
    - `--owns`: `packages/cli/src/arguments`, `packages/cli/src/cli/compilation/cache/test_verdict`, `packages/cli/src/cli/test_runner`, `packages/cli/src/cli/facade/cli_exports.zx`, `packages/cli/build/pkg.yaml`, `packages/cli/build/source.zig`, `packages/cli/build/standard.zig`, `packages/cli/src/cli/rx/preparation/project.zig`, `packages/cli/src/cli/test_classify.zig`, `packages/cli/src/cli/test_cmd.zig`, `packages/cli/src/main.zig`
- [x] **Track 588C — End-to-End `BT-9` `TestTier`, Verdict Cache & 1-Hop Routing Test Suite**
    - `--owns`: `packages/test/tests/standard/bt9_test_tier/bt9_test_tier_test.ts`, `packages/test/build/bt9_test_tier.zig`, `packages/test/build.zig`

## Verification Plan (Main Orchestrator Serial)

1. `cd packages/compiler && zig build test -Dstage0=... -Dgenerated-partitions=4`
2. `cd packages/compiler && zig build bootstrap-stage -Doptimize=ReleaseSmall -Dstage0=... -Dgenerated-partitions=4`
3. `python3 scripts/smoke_stage1.py` (`STAGE1_SMOKE=PASS`, `<= 1200MB` / `<= 12.0s`)
4. `cd packages/cli && zig build -Dstage0=... -Dgenerated-partitions=4 && zig build test -Dstage0=... -Dgenerated-partitions=4`
5. `cd packages/test && zig build test-standard-bt9-test-tier test-standard-test-doubles test-standard-bt8-security -Dstage0=... -Dgenerated-partitions=4`
6. Per-file `zxc format --write` / `zxc lint`, `node scripts/format.mjs`, `pnpm run format:check`, `pnpm run test:rules`, `check_repo_rules.py --base HEAD --check-serve`, `audit_wave.py --base HEAD --wave-gate --check-serve`.
