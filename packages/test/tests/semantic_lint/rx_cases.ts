const state_file = `import { createState } from "std:state"

export type Counter = { value: u64 }

export default createState<Counter>({ name: "counter_state", initialState: { value: 3 } })
`
const gateway = `<Gateway name="state" protocol="http">
    <Route method="GET" path="/read" service="read" />
</Gateway>
`
const service = `<Module>
    <State from="state" as="reader" />

    <Call fn="read" in={$state.reader.value} />

    <Return value={$ctx.read} />
</Module>
`
const identity = `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in
}
`

export default {
    'pkg.yaml': 'name: semantic-rx\nversion: 1.0.0\nentry: main.gateway.rx\n',
    'main.gateway.rx': gateway,
    'empty.gateway.rx': '<Gateway name="empty" protocol="http" />\n',
    'state.state.zx': state_file,
    'read.rx': service,
    'read.zx': identity
}
