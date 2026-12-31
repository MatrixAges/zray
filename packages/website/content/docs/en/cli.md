The CLI compiles ZX and RX modules, formats and lints sources, manages packages, verifies formal contracts, and generates hardware kernels. Build from the repository to obtain `zig-out/bin/zxc`, or use `zxc` if you have put that binary on `PATH`.

### Compile and Build

```sh
zxc packages/cli/examples/quote.zx --out /tmp/quote.zig
zxc build main.rx --out ./app
zxc build pkg.yaml --mode lib --out ./dist/pkg
zxc build main.rx --host node --out addon.node
zxc build main.rx --out ./app --watch --run -- --port 8080
```

| Command             | Purpose                                                                                                                                          |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| `zxc <source>`      | Emit Zig source from an entry `.zx` or `.rx` module (`--out`)                                                                                    |
| `zxc build <input>` | Build an executable, Node addon (`--host node`), or library (`--mode lib`), with optional `--target`, `--cpu`, `--optimize`, and `--watch --run` |

### Format, Lint, and Check

```sh
zxc format packages/cli/examples/quote.zx --write
zxc lint pkg.yaml --semantic --report-unreferenced
zxc check src --check-ownership
zxc check-rx --entry main.rx --project pkg.yaml
zxc report-unreferenced --reports comp.json cli=cli.json --fail-on-findings
```

| Command                   | Purpose                                                                                                                                    |
| ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `zxc format`              | Format `.zx`, `.rx`, or configuration files (`--check`, `--write`, `--kind`)                                                               |
| `zxc lint`                | Lint sources, manifests, semantic graphs (`--semantic`), or workspaces (`--workspace`)                                                     |
| `zxc check`               | Check `.zx`/`.rx` files or directories for ownership, copy warnings, and unreferenced code                                                 |
| `zxc check-rx`            | Validate RX modules or an `--entry` RX/Gateway/State project                                                                               |
| `zxc map`                 | List module paths, exported signatures (`--sig`), dependencies and effects (`--deps`). Use `--json` for JSON output                        |
| `zxc show`                | Inspect a module and locate callers (`--callers`). Use `--json` for JSON output                                                            |
| `zxc profile`             | Count copies, allocations and bounds checks in generated Zig (`--static`). Compare with a baseline (`--compare`) or output JSON (`--json`) |
| `zxc test`                | Classify, cache, and run affected tests (`--changed`, `--since`, `--classify-only`, `--json`)                                              |
| `zxc report-unreferenced` | Merge unreferenced-code JSON reports across packages                                                                                       |

### Verification and Hardware

| Command      | Purpose                                                                     |
| ------------ | --------------------------------------------------------------------------- |
| `zxc verify` | Run formal SMT verification (`--solver`, `--out`) on a module or `pkg.yaml` |
| `zxc fpga`   | Emit SystemVerilog (`--out`, optional `--clocked`) from a ZX source         |

### Package Management

Use `zxc pkg` to manage manifests, lockfiles, workspaces, and registry lookups:

- `zxc pkg init` — create a new `pkg.yaml` manifest
- `zxc pkg install` — resolve and install dependencies into `pkg.lock.json`
- `zxc pkg inspect` — inspect normalized manifest metadata as JSON
- `zxc pkg workspace` — inspect workspace members and configuration
- `zxc pkg graph` — print the resolved dependency graph
- `zxc pkg index` — inspect packages in a registry index
- `zxc pkg resolve` — resolve a package version range against an index

Scoped packages use `~scope/pkg` names in `pkg.yaml` (`name`, `dependencies`, and `workspace:` references such as `workspace:~scope/pkg@^1.0.0`); `@` is reserved exclusively for path prefixes. You can also define package-level path aliases in `pkg.yaml` under `prefixes` (for example `"@ops": shared/ops`) so modules can import `@ops/<subpath>`.

### Built-in Help and Paths

Pass `--help` or `-h` at any level (`zxc --help`, `zxc build --help`, `zxc pkg --help`, `zxc pkg init --help`) for exact options and rules.

Relative imports (`./`, `../`, `../../`) and numeric parent steps (`..N/`) resolve from their importing file within the owning package root. Ancestor anchors (`^<dir>/`), `@/` package-root imports, and `@<prefix>/` aliases resolve against the owning package root (or the CLI working directory when no project configuration is present), while scoped external packages use `~scope/pkg`. Run commands from a deliberate project root so the same import has the same meaning locally and in automation.

Continue with [diagnostics](/docs/troubleshooting) or [Zig host integration](/docs/host-integration).
