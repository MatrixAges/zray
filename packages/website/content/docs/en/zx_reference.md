Use this page as a compact syntax and behavior reference. Start with [write logic](/docs/write-logic) for a complete function.

### File contract

| File kind  | Contents                                                                      |
| ---------- | ----------------------------------------------------------------------------- |
| Executable | Imports, exported types/enums (optional `Context`), then one default function |
| Type-only  | One or more exported types/enums, no executable default function              |

The executable entry uses `Input`, `Output`, and the parameter name `in`. A default executable function may also declare `export type Context = { ... }` and accept a second read-only object parameter (`ctx: Context` or destructured `{ name }: Context`). `Context` must resolve to an object type, cannot use `mut`, is disallowed on `Seq` / `Cursor` generators and `export extern "c"` functions, and is supplied only through RX `<Provider ... args={{ ... }}>` rather than a direct `<Call>`. Imported executable functions accept one input value. Function imports use `camelCase`; local values use `snake_case`; types use `PascalCase`.

ZX uses no semicolons: an explicit `;` in code is a syntax error. Separate statements with a line break; a closing `}` can end the final statement of a block. Separate object type fields with commas or line breaks. Semicolons inside strings and comments remain ordinary content.

### Provider context parameter

```zx
export type Input = string

export type Context = { prefix: string }

export type Output = string

export default function (in: Input, { prefix }: Context): Output {
    return `[${prefix}] ${in}`
}
```

### Values and expressions

| Construct  | Supported shape                                                                                                                          |
| ---------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| Scalar     | `void`, `boolean` / `bool`, `number` / `f64`, integer widths, `f32`, `string`                                                            |
| Optional   | `name?: T` fields, standalone `T?`, `null`, `??`                                                                                         |
| Collection | `T[]` / `Array<T>`, tuple `[T, U]`                                                                                                       |
| Structured | Named types, objects, enums                                                                                                              |
| Context    | `export type Context = { ... }`, `(in: Input, ctx: Context)` / `({ name }: Context)` (read-only object from `<Provider args={{ ... }}>`) |
| Branch     | `if`, early `return`, conditional expression                                                                                             |
| Binding    | `const`, tuple destructuring, `_` discard                                                                                                |
| Mutable    | `mut name = place`, `mut bucket = m.get(k) ?? init`, `mut param: T`, `step(mut x)`                                                       |
| Boolean    | Short-circuit `&&` and `\|\|`                                                                                                            |
| String     | Byte equality; template interpolation of supported scalar values                                                                         |
| Copy       | `copy(value)`                                                                                                                            |
| Transform  | Lexically captured expression callbacks with value, index, and source array                                                              |
| Iteration  | `loop(initial, { while, next })` or `loop(initial, { while, do })`                                                                       |

General `for` and `while` statements are unsupported. The `while` rule inside `loop` is supported; see [collections and ownership](/docs/collections-and-ownership).

Template text normalizes literal CR and CRLF line endings to LF. Explicit `\r` escapes remain CR; literal LF, U+2028, and U+2029 are preserved. Ordinary string rules are unchanged.

### Unsupported assumptions

Do not write `let`, `var`, `throw`, general closures, or user-defined generics. ZX's familiar syntax is not a promise of TypeScript compatibility. There is no JavaScript runtime underneath the generated program.

### Capabilities

`zig:` and `lib:` imports require explicit external registration by the host compiler integration. They are not arbitrary module downloads or automatic access to native functions from the CLI. State operations likewise depend on a compilation and execution context supplied by the host.

### Runtime semantics

Numeric widths remain explicit. Invalid arithmetic and invalid indexing can fail at runtime. List mutation operations consume their input binding and return the updated list. A successful type check does not prove business preconditions or host transaction behavior.

Read [types and values](/docs/types-and-values), [collections and ownership](/docs/collections-and-ownership), and the [current compiler contract](https://github.com/MatrixAges/zray/blob/master/packages/compiler/README.md) for the detailed boundaries.

### match expressions

The match expression has two forms: `match { ... }` selects a result using complete boolean conditions; `match value { ... }` selects by a target value. The expression after `=>` is the result, and `_` is the default branch.

```zx
const shipping = match {
    discounted >= in.free_shipping_minimum => 0,
    _ => in.shipping_fee
}

const label = match status {
    "paid" => "ready",
    "pending" => "waiting",
    _ => "blocked"
}
```

Conditions are checked in source order and only the selected result is evaluated. In value mode, the target is evaluated once and must be a non-void scalar or enum. A single final `_` branch is required; trailing commas are allowed. Result types must agree. Use `&&` for conjunction. Ranges, destructuring, and chained comparisons are unsupported.
