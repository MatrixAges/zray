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
| Boolean    | Short-circuit `&&` and `\|\|` (parenthesize when mixing); vertical `condition` lists `( - a - and/or b )`                                |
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

### Boolean grouping and condition lists

Do not mix `&&` and `||` without explicit parentheses (the same grouping rule applies to `??`, bitwise, and arithmetic operators). Write `a || (b && c)` or `(a && b) || c`, extract named `const` bindings, or place separate terms in a `condition` list.

Keep inline `&&` and `||` expressions on a single line (`<= 3` logical terms normally, `<= 2` directly inside `if (...)`). Whenever a multi-term logical expression wraps across lines—including wrapping after `=`, `:`, `=>`, `return`, or `if (`—rewrite it as a vertical `condition` list `( - a - and/or b )` (`and`, `or`, `xor`, `nand`, `nor`, or `&&`/`||` aliases; evaluated top-to-bottom left-associatively, short-circuiting except `xor`, and never nested). Keep each list item on one line within **60 columns** (and `<= 3` logical terms), flattening longer items into separate named `const` bindings. Single-term comparisons or calls that wrap and single-line items inside multiline array or call arguments remain valid.

In `match { ... }` expressions, inline `condition` lists `( - a - and/or b ) => result` are allowed and recommended directly in arms whenever a multi-term condition wraps or exceeds **60 columns**. Flatten wrapped or > 60-column single-term arms and > 60-column list items into outer `const` bindings.

```zx
export type Input = {
    enabled: bool,
    cancelled: bool,
    override: bool,
    amount: u64,
    minimum: u64
}

export type Output = string

export default function (in: Input): Output {
    const can_ship = in.override || (in.enabled && !in.cancelled)

    const eligible = (
        - in.enabled
        - and !in.cancelled
        - or in.override
    )

    if (!can_ship || !eligible) {
        return "blocked"
    }

    return match {
        (
            - in.amount >= in.minimum
            - and !in.cancelled
            - and in.enabled
        ) => "approved",
        _ => "override"
    }
}
```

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

Conditions are checked in source order and only the selected result is evaluated. In value mode, the target is evaluated once and must be a non-void scalar or enum. A single final `_` branch is required; trailing commas are allowed. Result types must agree. Do not mix `&&` and `||` without parentheses, and use an inline `condition` list `( - a - and/or b ) => result` whenever a multi-term arm condition wraps or exceeds 60 columns (flattening wrapped or > 60-column single-term arms and > 60-column list items into outer `const` bindings). Chained comparisons and object/tuple destructuring patterns are unsupported.

### Typed JSON (std:json)

Import `json` from `"std:json"` for statically typed decoding and encoding without `<T>` type parameters. `json.decode(raw)` and `json.tryDecode(raw)` accept `string` or `u8[]` and infer the target type statically from context: an explicit binding (`const value: Type = ...`), function return `Output`, expected field/argument type, or `const [err, value]: [_, Type] = try json.decode(raw)`. `json.tryDecode(raw)` requires an optional target type `T?` and returns `null` when decoding fails.

`json.encode(value)` produces a compact JSON string, and `json.encodePretty({ value, indent })` formats output with an optional `indent` (`u8` or `u64`, defaulting to `2` and clamped to `16`). Supported types include scalars (`bool`, integer widths, `f32`, `f64`, `string`), optionals (`T?` and `name?: T`, where missing or `null` object fields decode to `null`), lists (`T[]`), fixed tuples (`[A, B]`), objects/structs (unknown fields are skipped; duplicate known fields and missing required fields are rejected), unit enums (encoded and decoded as variant name strings), tagged unions (unit variants as strings and payload variants as single-key objects `{"Variant": payload}`), `Map<string, V>`, and `JsonValue` as an escape hatch for dynamic subtrees.

```zx
import json from "std:json"
import { JsonValue } from "std:json"

export enum Role {
    Admin,
    Member
}

export enum Payload {
    Empty,
    Note(string)
}

export type User = {
    name: string,
    role: Role,
    tags: string[],
    nickname?: string,
    pair: [u64, string],
    scores: Map<string, u64>,
    payload: Payload,
    extra: JsonValue
}

export type Input = { raw: string, strict: bool }

export type Output = { compact: string, pretty: string, valid: bool }

export default function (in: Input): Output {
    if (in.strict) {
        const user: User = json.decode(in.raw)

        return {
            compact: json.encode(user),
            pretty: json.encodePretty({ value: user, indent: 2 }),
            valid: true
        }
    }

    const maybe: User? = json.tryDecode(in.raw)

    if (maybe.is_null) {
        return { compact: "", pretty: "", valid: false }
    }

    return {
        compact: json.encode(maybe),
        pretty: json.encodePretty({ value: maybe }),
        valid: true
    }
}
```
