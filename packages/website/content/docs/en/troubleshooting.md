Read the first diagnostic at its reported source location. Fixing the earliest invalid construct often removes later errors caused by the same assumption.

### Diagnostic format

```text
path:line:column:code:message
```

The code describes the failure category. Keep the message and source location when reporting a problem; a category alone is usually insufficient.

| Code                | Check first                                         |
| ------------------- | --------------------------------------------------- |
| `lexical`, `syntax` | Tokens, delimiters, and supported grammar           |
| `unsupported`       | Whether the construct exists in ZX                  |
| `contract`          | File role, Input/Output, and default function shape |
| `name`, `naming`    | Declarations, scope, and naming conventions         |
| `type_mismatch`     | Explicit scalar widths and structured data shape    |
| `return_path`       | Whether every required path returns a value         |
| `spacing`           | The compiler formatter's expected spacing           |
| `ownership`         | A borrowed or previously consumed value             |
| `module`            | Import paths, file roles, and dependency cycles     |
| `capability`        | Host registrations and access permissions           |

### An import cannot be resolved

Check the file exists, the import omits the `.zx` extension, and type imports point to type-only files while function imports point to executable files. Then check the path form:

- **Relative paths (`./`, `../`, `../../`) and `..N/`**: Relative paths start at the importing file. Raw imports with 3 or more leading `../` segments trigger `deep-relative-import`—use `..N/<subpath>` (or run `zxc format --write`) and verify `..N/` stays within the owning package root.
- **Ancestor anchors (`^<dir>/`)**: Confirm the named directory exists in the ancestor chain inside the package root. If multiple ancestor directories share the same name (`ambiguous-ancestor-prefix`), disambiguate with parent segments such as `^<parent>/<dir>/<subpath>`.
- **Package root (`@/`) and named prefixes (`@<prefix>/`)**: For `@/`, check the owning package or project root (or the CLI working directory when no project configuration exists). For `@<name>/`, verify it is declared in `pkg.yaml` `prefixes` or via a file-local `import prefix <name> from "..."` / `<Prefix as="..." from="..." />`, does not shadow `pkg.yaml` `prefixes` (`prefix-shadow-conflict`), and is actually used (`unused-prefix`).
- **Scoped packages (`~scope/pkg`)**: External scoped packages use `~scope/pkg` rather than `@scope/pkg`, since `@` is reserved for paths and prefixes.

### A list cannot be used again

Find the first operation that consumed the binding. Continue with that operation's returned list, or copy it with `copy(x)` before the point where two independent owners are needed. Renaming a consumed value does not restore its ownership.

For multi-step in-place updates on an owned container or fixed array without allocating copies, use a local `mut` projection (`mut xs = buf`, `mut bucket = m.get(k) ?? []`) or a helper with a `mut` parameter (`step(mut items)`). If the compiler reports an overlapping `mut` borrow, bind read-only subexpressions first (`const n = xs.length` before `step(mut xs, n)` instead of `step(mut xs, xs.length)`), avoid passing two `mut` borrows from the same root or overlapping indices, and do not read the parent container while a `mut` projection on it is still live.

### Formatting fails

Run `zxc format file.zx` to inspect formatted output, then use `--write` when you intend to replace the file. `--check` exits with status 1 when the file differs. The formatter is focused on ZX's supported spacing rules; it is not a general TypeScript formatter.

### XML validates but the application does not run

The current RX package validates a constructed AST and its module graph. It does not include an XML parser, expression evaluator, scheduler, or automatic ZX binding. Identify the host that supplies these missing layers before debugging the declaration as a running service.

### Report a reproducible issue

Include the source revision, Zig version, command and working directory, smallest relevant files, complete diagnostic, and expected behavior. For generated Zig failures, also include the generated source and the host integration boundary.
