State is an explicit compiler and host boundary. A Store declaration describes data; a running host must implement how that data is read, changed, and committed.

### Separate the three layers

| Layer                  | Responsibility                                                         |
| ---------------------- | ---------------------------------------------------------------------- |
| RX Store declarations  | Describe objects and fields                                            |
| ZX compilation context | Register handles and allowed access                                    |
| Execution host         | Supply values, lifetime, concurrency, persistence, and commit behavior |

The current repository does not automatically link an RX Store file into a ZX execution context. Do not assume a matching name creates a usable capability.

### Supply capabilities deliberately

Host integration registers Store capabilities through `compileWithContext` or the project compilation context. Read and write permissions are independent. The generated stateful entry point receives the host context in addition to its arena and input.

The command-line compiler cannot infer application-specific handles from a Store XML file. Use the compiler integration API when compilation requires those handles.

### Define commit semantics before writing state

For each operation, decide which values form one consistent snapshot, which version is checked, and what happens when a competing update wins. The host owns locking, versions, persistence, and atomic publication across objects.

A compiler check is not a transaction manager. If an operation updates two objects, a host that writes them independently can still expose partial state.

### Keep pure work separate

Prefer typed input and output for calculations that do not need state. Pass the necessary snapshot into a pure ZX function, then let the host apply the result under its commit policy. Introduce Store access only where direct capability access is required.

### Scoped wrapping layers with Provider

In RX orchestration, `<Provider>` wraps a scoped block (`<Provider ...> ... </Provider>`) and automatically restores the outer binding when exiting `</Provider>`. A self-closing `<Provider ... />` remains supported for backward compatibility and applies from that point to the end of its enclosing block.

- **Whole capability vs. single method**: `capability="cap"` replaces the whole capability and requires the `with` module to implement every called method. `capability="cap.method"` overrides one method with a matching ZX function (or module exporting that method), while remaining methods delegate to the outer layer.
- **Unified `with` stacking and truncation**: An inner `<Provider>` overrides outer ones for its wrapped steps. When the `with` implementation calls the same capability, it delegates to the enclosing outer layer so layers stack onion-style (including across submodules). When the `with` implementation omits calling that capability, it truncates and replaces outer layers.
- **Injected `args` and read-only `Context`**: `<Provider capability="..." with="..." args={{ ... }}>` accepts static constants or dynamic `$in`, `$ctx`, and `$state` expressions and passes them into the replacement ZX function's second read-only object parameter `(in: Input, ctx: Context)` or `(in: Input, { name }: Context)`, leaving `Input` unchanged.
- **Transparent `$ctx.*` dataflow**: `<Provider>` does not create an isolated variable scope; `$ctx.<step>` results produced inside `<Provider>...</Provider>` remain directly accessible after `</Provider>`.

```zx
import log from "std:log"

export type Input = string

export type Context = { name: string }

export type Output = void

export default function (in: Input, { name }: Context): Output {
    log.error(`[${name}] ${in}`)
}
```

```rx
<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="./tag_error" args={{ name: "api" }}>
        <Provider capability="logger.error" with="./tag_error" args={{ name: "db" }}>
            <Call fn="./log_connected" in={$in} />
        </Provider>

        <Call fn="./log_connected" in={$in} />
    </Provider>

    <Call fn="./log_connected" in={$in} />
</Module>
```

Read [Gateway and Store declarations](/docs/gateway-and-store) for the structural vocabulary and [capabilities](/docs/capabilities) for implementation limits.
