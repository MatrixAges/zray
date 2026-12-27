Paths identify modules. Keep file placement aligned with business responsibilities so imports remain understandable without a registry of arbitrary aliases.

### RX service paths

`Call.module` and `Import.from` resolve `.rx` modules against the calling module (omitting `.rx`: `./load` and `load.rx` refer to the same sibling module). `Call.fn`, `Module.fn`, and `Type.from` resolve `.zx` modules (omitting `.zx`; `Call.fn` and `Module.fn` also support `<module>.<exportName>` for named exports), and `State.from` resolves `.state.zx` files.

All RX path attributes (`Call.module`, `Call.fn`, `Module.fn`, `Type.from`, `State.from`, `Import.from`) share the same orthogonal path forms:

| Form                                                                     | RX behavior                                                  |
| ------------------------------------------------------------------------ | ------------------------------------------------------------ |
| `users/load`, `./load`, `../shared/load`, `../../shared/load`            | 0–2 levels relative to the caller, within the package root   |
| `..3/shared/load` (`..N/<subpath>`, `N >= 1`)                            | Numeric parent-step path, within the owning package root     |
| `^shared/load`, `^parent/shared/load`                                    | Ancestor directory anchor within the owning package root     |
| `@/shared/load`                                                          | Owning package or project root                               |
| `@ops/double` (`@<name>/<subpath>`)                                      | File-local `<Prefix>` or package `pkg.yaml` `prefixes` entry |
| `~acme/orders/create`, `orders/create` (`<pkg>/...`)                     | Scoped (`~scope/pkg`) or unscoped package export path        |
| `/users/load`                                                            | Rejected: absolute path                                      |
| A path escaping the owning package or project root                       | Rejected                                                     |
| Backslashes, colons (outside `std:`/`zig:`/`c:`), or a trailing slash    | Rejected                                                     |
| `app.rx`, a Gateway file, or a State file (`.state.zx`) as an RX service | Rejected                                                     |

`app.rx` is a reserved basename. Do not use it for an ordinary module, including inside a nested directory. Path normalization is lexical; it does not resolve filesystem symlinks.

### Declaring a dependency

```rx
<Module>
    <Prefix as="ops" from="@/shared/ops" />

    <Import from="shared/validate" />

    <Call module="orders/create" in={$in} />

    <Call fn="@ops/double" />

    <Return value={$ctx.double} />
</Module>
```

`<Prefix as="..." from="..." />` declares a file-local compile-time path prefix at the top of `<Module>` (before `<Type>`, `<State>`, `<Args>`, and execution steps). Omit `@` in `as` and reference it as `@<name>/<subpath>`. `from` accepts relative paths, `..N/`, `^<dir>/`, `@/`, `pkg.yaml` `@<prefix>/`, or package paths (not `std:`/`zig:`/`c:` or another file-local `<Prefix>`), cannot shadow `pkg.yaml` `prefixes`, and must be used in the module.

An `Import` declares a graph edge; it does not execute the imported module and has no `as` alias. A service call already declares its own edge, so do not add a duplicate import just to enable it.

### ZX imports

ZX file imports must omit the `.zx` extension. Use `./calculate_quote`; an explicit `./calculate_quote.zx` import is rejected. Every module specifier is partitioned orthogonally by its leading characters:

| Form                                              | Meaning and rules                                                                                                                                                                                                                                                                                      |
| ------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `./...`, `../...`, `../../...`                    | 0–2 levels relative to the importing file                                                                                                                                                                                                                                                              |
| `..N/<subpath>`                                   | Jump up `N` parent directories (`N >= 1`, no leading zero), staying within the package root. `zxc format` folds `>=3` raw `../` into `..N/` and expands `..1/`/`..2/` back to `../`/`../../`; `zxc lint` rejects raw `>=3`-level `../` (`deep-relative-import`)                                        |
| `^<dir>/<subpath>`                                | Ancestor directory anchor inside the package root. Duplicate ancestor names trigger `ambiguous-ancestor-prefix`; disambiguate with parent segments like `^<parent>/<dir>/<subpath>`                                                                                                                    |
| `@/<subpath>`                                     | Owning package or project root, or the CLI working directory when no project configuration is present                                                                                                                                                                                                  |
| `@<name>/<subpath>`                               | Named path prefix from file-local `import prefix <name> from "<base>"` or `pkg.yaml` `prefixes: { "@<name>": "<dir>" }`. `import prefix from "./prefix"` remains a valid default import. Shadowing `pkg.yaml` `prefixes` (`prefix-shadow-conflict`) and unused prefixes (`unused-prefix`) are rejected |
| `~<scope>/<pkg>[/<subpath>]`                      | Scoped package name (replaces `@scope/pkg`; `@` is reserved exclusively for paths and prefixes)                                                                                                                                                                                                        |
| `<pkg>[/<subpath>]`, `std:`, `lib:`, `zig:`, `c:` | Unscoped packages, standard library modules, libraries, and native interfaces                                                                                                                                                                                                                          |

```zx
import prefix ops from "@/pricing/ops"

import round from "~acme/math/round"

import applyDiscount from "@ops/discount"

import calculateQuote from "./calculate_quote"

import type { Money } from "./types"

export type Input = Money

export type Output = Money

export default function (in: Input): Output {
    return round(applyDiscount(calculateQuote(in)))
}
```

`zxc format` sorts ZX imports into five groups: file-local `import prefix` declarations, built-ins and packages (`std:`, `zig:`, `c:`, `~scope/pkg`, `<pkg>`), package-internal anchors (`@/`, `@<prefix>/`, `^<dir>/`), relative paths (`..N/`, `../../`, `../`, `./`), and `import type` statements (using the same inner sub-ordering).

A directory `index.zx` barrel may only re-export local `./...` modules inside its directory subtree; re-exporting `../`, `..N/`, `^<dir>/`, `@/`, `@<prefix>/`, or external packages is rejected.

Default function imports come from executable ZX files. Shared type and enum imports come from type-only files. A type-only file exports at least one type or enum and has no default function. Do not use an executable module's `Input` export as a substitute for a shared type module.

An extensionless file reference only gains `.zx`; it does not search arbitrary language extensions. Package names and `std:`, `lib:`, `zig:`, and `c:` imports follow their own module resolution rules.

### Keep both graphs acyclic

The compiler checks dependencies, including unused imports. A branch that never executes cannot make a cyclic dependency acceptable. Move shared work into a lower-level module and pass parent-owned values as input.

Continue with [dependency design](/docs/keep-dependencies-acyclic).
