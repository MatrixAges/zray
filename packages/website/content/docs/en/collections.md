ZX makes list transformations and ownership visible. Treat an input collection as borrowed data. Copy it with `copy(x)` when you need an owned value for a consuming operation.

### Transform without a general loop

```zx
export type Input = u64[][]

export type Output = u64[]

export default function (in: Input): Output {
    return in.map(
        (row) =>
            row.filter((item) => item > 2).value.reduce(
                (sum, item) => sum + item,
                0
            ).part
    ).value
}
```

`map`, `filter`, `every`, and `some` pass `(value, index, array)` to their callback. `reduce` passes `(accumulator, value, index, array)`. Declare only the parameter prefix you need. Indices are `u64`; filter reports positions in the input array.

Callbacks can read outer bindings by lexical capture. The compiler carries the referenced values into an ordinary Zig loop without allocating a dynamic closure. Reference data remains borrowed. Callbacks have expression bodies, may call imported functions, and cannot capture Task handles or access State.

The initial accumulator for `reduce` is optional. Without it, the first element seeds the result and callbacks begin at the second element; an empty array returns `IndexOutOfBounds`. `every` and `some` short-circuit, returning `true` and `false` respectively for an empty array. A non-reduce method's optional second argument is evaluated once in order, but does not supply context to an arrow callback; refer to outer bindings directly.

### Repeat according to state

`loop` takes an initial state and inline rules, then returns the final state of the same type. `while` checks the state first; `next` produces the next state when the condition is true.

```zx
const result = loop(initial, {
    while: state => state.remaining > 0,
    next: state => {
        state.remaining -= 1
        state.processed += 1
    }
})
```

Use `do` instead of `next` to run the step at least once and check the updated state afterward. The rules cannot contain both. The condition returns `bool`; the step must be an update block. It may contain local `const` bindings, `if`, and `switch`, but cannot return early or write to State.

`loop` takes only its initial state and rules. Each callback declares one state parameter and may read inputs and const bindings from the current function scope by name. Only the loop state can be updated; these references do not create storable or escaping closure values. An existing initial-state binding remains readable; the update does not mutate it. Bind the result to a new outer `const`. RX must use `Call.fn` to invoke the ZX module containing `loop`; function and method calls are not allowed inside RX attribute values. There is no `forEach` operation.

The compiler emits ordinary Zig loops. Storage reuse depends on ownership and alias analysis; using `loop` does not guarantee that every application operation avoids allocation. See the [loop reference](https://github.com/MatrixAges/zray/blob/master/docs/2026-10-06/loop使用参考.md) for syntax and verified boundaries.

### Carry the updated list forward

Consuming operations return a tuple. Bind the resulting list to a new name and discard an unneeded result with `_`.

```zx
export type Input = u64[]

export type Output = u64[]

export default function (in: Input): Output {
    const items = copy(in)

    const [with_item, _] = items.push(7)
    const [rest, removed] = with_item.pop()
    const [ordered, _] = rest.sort()
    const [reversed, _] = ordered.reverse()

    return reversed
}
```

After a consuming operation, do not reuse the old list binding. If you must preserve the original value for another branch, copy it with `copy(x)` at the point where ownership separates.

### Operation results

| Operation                            | Result        | Constraint                                                          |
| ------------------------------------ | ------------- | ------------------------------------------------------------------- |
| `push(item)`                         | `[T[], void]` | Consumes the original list                                          |
| `concat(items)`                      | `[T[], void]` | Produces the updated list                                           |
| `pop()`                              | `[T[], T?]`   | Removed value is optional                                           |
| `sort()`                             | `[T[], void]` | Numeric or string elements; no comparator callback                  |
| `reverse()`                          | `[T[], void]` | Returns the reordered list                                          |
| `with(index, value)`                 | `T[]`         | Replaces one element; a `u64` index, with no length change          |
| `splice(start, count, replacements)` | `[T[], T[]]`  | `start` and `count` are `u64`; second result contains removed items |

List indexing is bounds checked and can fail. Do not use an out-of-range access as an optional-value lookup.

`with` expresses a single-element replacement in an ordinary function and returns the updated list directly. It follows ZX state-index update order: evaluate the target and index, check bounds, then evaluate the replacement value. An invalid index returns `IndexOutOfBounds`. The original list's observable value is preserved; storage is reused only when the compiler proves exclusive consumption. Negative indices and list expansion are not supported. See the [replacement and entry-point reference](https://github.com/MatrixAges/zray/blob/master/docs/2026-10-09/流程状态自举/列表替换与根导出参考.md) for the complete contract.

### Mutable value semantics (`mut`)

For multi-step updates on owned containers or fixed arrays, ZX provides function-local `mut` projections and `mut` parameters without sacrificing value semantics or deterministic memory management.

- **Single-owner layout and deterministic release**: Lists (`T[]`), `Map<K, V>`, and `Set<T>` use a single-owner 24-byte container representation with deterministic release at the end of ownership—no garbage collector or reference counting. In-place `mut` updates modify owned storage directly; only call `copy(x)` when you intentionally need to keep an older snapshot intact after mutating.
- **Local `mut` slot and element projections**: Bind a `mut` projection to an owned place expression (`mut xs = buf`, `mut node = s.nodes[i]`) or perform a single-probe in-place `Map` update (`mut bucket = s.m.get(k) ?? []`). Once bound, you can write elements and fields in place (`xs[0] = 1`, `node.count += 1`, `bucket = bucket.push(v).value`). The right-hand side must be a place expression or `m.get(k) ?? init`, never a bare literal or constructor call.
- **`mut` parameters and forwarding**: Private or exported ZX functions can declare `mut` parameters (`function step(mut items: u64[], delta: u64): void`). Outer call sites must mark the passed argument with `mut` (`step(mut items, delta)`). When forwarding an existing `mut` parameter or `mut` projection to another `mut` helper from inside a `mut` function or projection, omit `mut` at the inner call site (`bumpAt(items, delta)`).

```zx
export type Entry = { key: u64, value: u64 }

export type Input = { entries: Entry[], bonus: u64 }

export type Output = { grouped: Map<u64, u64[]>, total: u64 }

export default function (in: Input): Output {
    const buf: u64[] = Array.filled(in.entries.length, 0)
    const grouped: Map<u64, u64[]> = Map.empty()

    mut xs = buf

    if (xs.is_not_empty) {
        xs[0] = 1
    }

    return loop({ i: 0, totals: xs, grouped }, {
        while: s => s.i < in.entries.length,
        next: s => {
            const entry = in.entries[s.i]
            mut bucket = s.grouped.get(entry.key) ?? []
            bucket = bucket.push(entry.value).value
            stepTotals(mut s.totals, s.i, in.bonus)
            s.i += 1
        },
        return: s => ({
            grouped: s.grouped,
            total: s.totals.reduce((acc, v) => acc + v, 0).part
        })
    })
}

function stepTotals(mut totals: u64[], index: u64, bonus: u64): void {
    bumpAt(totals, index, bonus)
}

function bumpAt(mut totals: u64[], index: u64, bonus: u64): void {
    totals[index] += bonus
}
```

`mut` borrows obey strict function-local exclusivity and zero-escape rules:

- **Read-only roots cannot be borrowed `mut`**: Function inputs (`in`, `in.*`), `useState` snapshots, module `export const` bindings, `walk` frames, and outer read-only bindings captured by `loop` cannot be projected or passed as `mut`.
- **Call-site `mut` discipline**: Outer callers must write `mut` on `mut` parameters and must not place `mut` on non-`mut` parameters; inner forwarding from an active `mut` parameter or projection omits `mut`.
- **No overlapping reads or double `mut` borrows**: Do not combine a `mut` borrow with another read or `mut` borrow of the same root or overlapping index in one call or live range. Bind read-only subexpressions first (`const n = xs.length`, then `step(mut xs, n)` instead of `step(mut xs, xs.length)`), do not pass `swap(mut a[i], mut a[j])`, and do not read a parent container while a `mut` projection into it is still live.
- **Zero escape**: `mut` bindings and projections cannot be returned with `return`, captured by closures (`.map`, `.parallelMap`, `async` tasks) or generator `yield`, or used on `extern "c"` parameters.
- **Pure orchestration boundary**: RX `<Call>`, `<Module>`, and `<Loop>` boundaries remain strictly value-in/value-out and cannot invoke ZX functions with `mut` parameters.

The host owns allocation lifetime. Returning a list does not transfer its arena into a garbage collector. Continue with [host integration](/docs/host-integration).
