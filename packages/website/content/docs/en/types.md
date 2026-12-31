ZX assigns concrete types before generating Zig. It does not use JavaScript's single numeric type or implicit coercion rules.

A string’s `length` counts UTF-8 bytes. `text[index]` takes a `u64` index and returns a `u8` byte; an out-of-range index produces `IndexOutOfBounds`. This is byte access, not Unicode character indexing. Reading does not copy the string, and indexed writes are not allowed.

### Familiar type names

| Source type | Default ZX type        |
| ----------- | ---------------------- |
| `number`    | `f64`                  |
| `boolean`   | `bool`                 |
| `string`    | Immutable UTF-8 string |
| `void`      | No output value        |
| `Array<T>`  | `T[]`                  |

`number` uses IEEE 754 double precision, with a safe integer range of ±(2^53 − 1). Use explicit integer types for larger exact integers; represent money in integer minor units where appropriate. These names reuse existing types and do not initialize values automatically. `bigint`, `symbol`, `any`, `unknown`, dynamic `object`, and standalone `undefined`, `null`, or `never` types are unsupported. Use `null` with `T?` for absence. This does not change literal inference or add JavaScript coercion.

### Choose a scalar

| Type                      | Intended value                        |
| ------------------------- | ------------------------------------- |
| `bool`                    | `true` or `false`                     |
| `u8`, `u16`, `u32`, `u64` | Unsigned integers of the stated width |
| `i32`, `i64`              | Signed integers                       |
| `f32`, `f64`              | Floating-point values                 |
| `string`                  | String data                           |
| `void`                    | No value                              |

Choose widths at boundaries deliberately. Existing integer variables do not implicitly widen, and integer variables do not implicitly become floats. Literals can take their type from context. Without a contextual type, positive integers default to `u64`, negative integers to `i64`, and decimal or exponent literals to `f64`.

### Shape structured data

```zx
export type Input = {
    amount: u64
    label?: string
    adjustments: u64[]
}

export type Output = {
    amount: u64
    label: string
}

export default function (in: Input): Output {
    return { amount: in.amount, label: in.label ?? "untitled" }
}
```

Write nullable object fields as `name?: T`. Standalone nullable type expressions use `T?`, such as `export type Output = string?`. `items?: T[]` makes the list nullable; `items: T?[]` makes its elements nullable. `T[]` is a list. `[T, U]` is a tuple. Objects, named types, and enums let the compiler check the shape of a boundary before execution.

### Check arithmetic assumptions

Integer division truncates toward zero. Remainders follow the dividend's sign. Invalid arithmetic is a runtime failure rather than a JavaScript-style coercion or an automatically recovered value. Validate business preconditions before performing operations that can fail.

`&&`, `||`, `??`, and conditional expressions short-circuit. String equality compares bytes. Do not assume structural deep equality for lists or objects.

Do not mix `&&` and `||` without parentheses (just as `??`, bitwise, and arithmetic operators require explicit grouping): write `a || (b && c)` or `(a && b) || c`, extract named `const` bindings, or split terms into a vertical `condition` list.

Keep inline `&&` / `||` expressions on one line (`<= 3` logical terms normally, `<= 2` directly inside `if (...)`). Whenever a multi-term logical expression wraps across lines—including wrapping after `=`, `:`, `=>`, `return`, or `if (`—use a vertical `condition` list `( - a - and/or b )` instead, keeping each bullet item on one line within **60 columns** (flatten longer items into separate named bindings). Single-term comparisons or calls that wrap and single-line items inside multiline array or call arguments remain valid.

### Keep names predictable

Use `snake_case` for values, `camelCase` for imported functions, and `PascalCase` for types. A default executable function is anonymous and its input parameter is named `in`.

Continue with [collections and ownership](/docs/collections-and-ownership).
