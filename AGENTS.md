# zray

- Always set `export ZXC_RESIDENT_GENERATOR=0` before running `zig` or `zxc`.
- CLI binary: `./packages/cli/zig-out/bin/zxc` (`build`, `check-rx`, `fmt`, `lint`, `verify`).
- Run `python3 scripts/check_repo_rules.py --files --check-serve` to verify repository rules and `zig build` / `zig build test` inside packages.
- On-demand skill: read [skills/zray-constraints/SKILL.md](skills/zray-constraints/SKILL.md) ONLY when you need to confirm architecture boundaries, self-hosting/benchmark criteria, RX/ZX/`<Store>` pitfalls, or Zig 0.17.1/macOS build workarounds.
