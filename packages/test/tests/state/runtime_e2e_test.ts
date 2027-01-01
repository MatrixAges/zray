import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { once } from 'node:events'
import { createRequire } from 'node:module'
import { cpSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { test } from 'node:test'
import { setTimeout } from 'node:timers/promises'

const compiler = resolve(process.argv[2])
const zig_exe = process.argv[3]
const ref_host_gen = process.argv[4] ? resolve(process.argv[4]) : null
const require = createRequire(import.meta.url)

function snapshotDirHashes(directory: string): Record<string, string> {
    const result: Record<string, string> = {}

    for (const entry of readdirSync(directory, { withFileTypes: true })) {
        const path = join(directory, entry.name)

        if (entry.isDirectory()) {
            for (const [name, digest] of Object.entries(snapshotDirHashes(path))) {
                result[`${entry.name}/${name}`] = digest
            }
        } else {
            result[entry.name] = createHash('sha256').update(readFileSync(path)).digest('hex')
        }
    }

    return result
}

function runCommand(command: string, argv: Array<string>, cwd: string): string {
    const result = spawnSync(command, argv, { cwd, encoding: 'utf8', timeout: 180_000 })

    assert.ifError(result.error)
    assert.equal(result.signal, null, result.stderr)
    assert.equal(result.status, 0, result.stderr)

    return result.stdout
}

function counterStateSource(initialCount: number): string {
    return `import { createAction, createSelector, createState } from "std:state"

import { Mode } from "./types"

import type { Counter } from "./types"

export const counter = createState<Counter>({
    name: "counter",
    initialState: {
        count: ${initialCount},
        mode: Mode.Normal
    },
    reducers: {
        added: (state, delta: u64) => {
            state.count += delta
            state.mode = Mode.Boosted
        },
        reset: state => {
            state.count = 0
            state.mode = Mode.Normal
        }
    },
    extraReducers: {
        "counter/reset_to": (state, target: u64) => {
            state.count = target
        },
        "counter/clear": state => {
            state.count = 0
            state.mode = Mode.Normal
        }
    }
})

export const reset_to = createAction<u64>("counter/reset_to")
export const clear_all = createAction("counter/clear")
export const select_double = createSelector(counter, s => s.count * 2)
export const select_tripled_plus = createSelector(counter, s => {
    const shifted = s.count + 1
    return shifted * 3
})
`
}

function writeProjectFiles(root: string, files: Record<string, string>) {
    for (const [rel, content] of Object.entries(files)) {
        const target = join(root, rel)

        mkdirSync(dirname(target), { recursive: true })
        writeFileSync(target, content)
    }
}

test('S0 runtime E2E: State hooks, Dispatch, shared aliases, parallel read-only, fresh restart, and zero persistence', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s0-runtime-'))
    const project = join(directory, 'project')
    const execution = join(directory, 'run')
    const application = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')

    try {
        mkdirSync(project)
        mkdirSync(execution)

        writeProjectFiles(project, {
            'types.zx': `export enum Mode {
    Normal,
    Boosted
}

export type Counter = {
    count: u64,
    mode: Mode
}
`,
            'counter.state.zx': counterStateSource(2),
            'bump_hooks.zx': `import { useDispatch, useState } from "std:state"

import { clear_all, counter, reset_to } from "./counter.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [val, set_counter] = useState(counter)
    const { added, reset } = useDispatch(counter)

    const dispatch = useDispatch()

    set_counter(s => ({
        ...s,
        count: val.count + in
    }))

    added(4)
    reset()
    dispatch(reset_to(10))
    dispatch(clear_all())
    added(in + 5)

    return val.count
}
`,
            'alias_reader.rx': `<Module>
    <State from="counter" as="beta" />

    <Call fn="read_alias" in={$state.beta.counter.count} />

    <Return value={$ctx.read_alias} />
</Module>
`,
            'read_alias.zx': `import { useSelector, useState } from "std:state"

import { counter, select_double, select_tripled_plus } from "./counter.state"

export type Input = u64

export type Output = {
    state_count: u64,
    hook_count: u64,
    doubled: u64,
    tripled_plus: u64
}

export default function (in: Input): Output {
    const [val, _] = useState(counter)

    const doubled = useSelector(select_double)
    const tripled_plus = useSelector(select_tripled_plus)

    return {
        state_count: in,
        hook_count: val.count,
        doubled,
        tripled_plus
    }
}
`,
            'main.rx': `<Module>
    <State from="counter" as="alpha" />

    <Dispatch action="alpha.counter.added" payload={$in} />

    <Call fn="bump_hooks" in={$in} />

    <Parallel>
        <Call module="alias_reader" />
        <Call fn="read_alias" in={$state.alpha.counter.count} />
    </Parallel>

    <Return
        value={{
            initial_before_bump: $ctx.bump_hooks,
            alpha_read: $ctx.read_alias,
            beta_read: $ctx.alias_reader
        }}
    />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--out', application], project)

        const baseline = snapshotDirHashes(directory)

        for (const inc of [0, 3, 17]) {
            const parsed = JSON.parse(runCommand(application, [String(inc)], execution))
            const expected_final = inc + 5

            assert.deepEqual(parsed, {
                initial_before_bump: 2 + inc,
                alpha_read: {
                    state_count: expected_final,
                    hook_count: expected_final,
                    doubled: expected_final * 2,
                    tripled_plus: (expected_final + 1) * 3
                },
                beta_read: {
                    state_count: expected_final,
                    hook_count: expected_final,
                    doubled: expected_final * 2,
                    tripled_plus: (expected_final + 1) * 3
                }
            })
        }

        const first_run = runCommand(application, ['7'], execution)

        runCommand(application, ['99'], execution)
        assert.equal(runCommand(application, ['7'], execution), first_run)
        assert.deepEqual(readdirSync(execution), [])
        assert.deepEqual(snapshotDirHashes(directory), baseline)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S0 runtime failure discard: failed setter does not commit and preserves prior committed state', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s0-failure-'))
    const project = join(directory, 'project')
    const addon_path = join(directory, 'app.node')

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'types.zx': `export enum Mode {
    Normal,
    Boosted
}

export type Counter = {
    count: u64,
    mode: Mode
}
`,
            'counter.state.zx': counterStateSource(10),
            'step.zx': `import { useState } from "std:state"

import { counter } from "./counter.state"

export type Input = {
    op: u64,
    delta: u64
}

export type Output = u64

export default function (in: Input): Output {
    const [val, set_counter] = useState(counter)

    const items: u64[] = [val.count]

    if (in.op == 1) {
        set_counter({
            ...val,
            count: val.count + in.delta
        })

        return val.count + in.delta
    }

    if (in.op == 2) {
        set_counter({
            ...val,
            count: 999
        })

        return items[1]
    }

    return val.count
}
`,
            'main.rx': `<Module>
    <State from="counter" as="counter_state" />

    <Call fn="step" in={$in} />

    <Return value={$ctx.step} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon_path], project)

        const loaded = require(addon_path) as {
            execute: (input: { op: bigint; delta: bigint }) => bigint
        }

        assert.equal(loaded.execute({ op: 0n, delta: 0n }), 10n)
        assert.equal(loaded.execute({ op: 1n, delta: 5n }), 15n)
        assert.throws(() => loaded.execute({ op: 2n, delta: 0n }))
        assert.equal(loaded.execute({ op: 0n, delta: 0n }), 15n)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test(
    'S0 watch mode tracks .state.zx and transitive type edits and recovers from syntax errors',
    { timeout: 240_000 },
    async () => {
        const directory = mkdtempSync(join(tmpdir(), 'zxc-s0-watch-'))
        const project = join(directory, 'project')
        const output = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')

        mkdirSync(project)

        const typesSource = (bonus: number) => `export const base_bonus: u64 = ${bonus}

export type Counter = {
    count: u64
}
`

        const stateSource = (initialCount: number) => `import { createSelector, createState } from "std:state"

import type { Counter } from "./types"

export const counter = createState<Counter>({
    name: "counter",
    initialState: {
        count: ${initialCount}
    },
    reducers: {
        bumped: state => {
            state.count += 1
        }
    }
})

export const select_total = createSelector(counter, s => s.count + 2)
`

        writeProjectFiles(project, {
            'types.zx': typesSource(5),
            'counter.state.zx': stateSource(10),
            'read.zx': `import { useSelector, useState } from "std:state"

import { counter, select_total } from "./counter.state"
import { base_bonus } from "./types"

export type Input = u64

export type Output = {
    count: u64,
    total: u64
}

export default function (in: Input): Output {
    const [val, _] = useState(counter)

    const selector_total = useSelector(select_total)

    return {
        count: val.count + in,
        total: selector_total + base_bonus
    }
}
`,
            'main.rx': `<Module>
    <State from="counter" as="counter_state" />

    <Dispatch action="counter_state.counter.bumped" />

    <Call fn="read" in={$in} />

    <Return value={$ctx.read} />
</Module>
`
        })

        const typesPath = join(project, 'types.zx')
        const statePath = join(project, 'counter.state.zx')
        const child = spawn(compiler, ['build', 'main.rx', '--watch', '--out', output], { cwd: project, stdio: 'pipe' })
        let stderr = ''
        let failure: Error | undefined
        let closed = false

        child.stderr.setEncoding('utf8').on('data', chunk => {
            stderr += chunk
        })
        child.stdout.resume()
        child.on('error', error => {
            failure = error
        })
        child.on('close', () => {
            closed = true
        })

        async function waitFor(predicate: () => boolean) {
            const deadline = Date.now() + 45_000

            while (!predicate()) {
                if (failure) throw failure
                assert.equal(closed, false, stderr)
                assert.ok(Date.now() < deadline, stderr)
                await setTimeout(100)
            }
        }

        function built(): number {
            return stderr.split('zxc watch: built ').length - 1
        }

        function execute(arg: number) {
            return JSON.parse(runCommand(output, [String(arg)], project)) as { count: number; total: number }
        }

        function binaryHash(): string {
            return createHash('sha256').update(readFileSync(output)).digest('hex')
        }

        try {
            await waitFor(() => built() >= 1)
            assert.deepEqual(execute(3), { count: 14, total: 18 })

            let builds = built()
            writeFileSync(statePath, stateSource(20))
            await waitFor(() => built() > builds)
            assert.deepEqual(execute(3), { count: 24, total: 28 })

            builds = built()
            writeFileSync(typesPath, typesSource(12))
            await waitFor(() => built() > builds)
            assert.deepEqual(execute(3), { count: 24, total: 35 })

            const baseline = binaryHash()
            const offset = stderr.length
            writeFileSync(statePath, 'export default function broken() { return 1 }\n')
            await waitFor(() => /counter\.state\.zx:/.test(stderr.slice(offset)))
            assert.equal(binaryHash(), baseline)
            assert.deepEqual(execute(3), { count: 24, total: 35 })

            builds = built()
            writeFileSync(statePath, stateSource(30))
            await waitFor(() => built() > builds)
            assert.deepEqual(execute(3), { count: 34, total: 45 })
        } finally {
            if (!closed) {
                const completion = once(child, 'close')

                child.kill('SIGTERM')
                await completion
            }

            rmSync(directory, { recursive: true, force: true })
        }
    }
)

test('S1b runtime E2E: multi-slice atomic commit and failure rollback across useState, useDispatch, and shared extraReducers', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s1b-multi-'))
    const project = join(directory, 'project')
    const addon_path = join(directory, 'app.node')

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'metrics.state.zx': `import { createAction, createState } from "std:state"

export type Counter = {
    value: u64
}

export type Audit = {
    writes: u64,
    last_delta: u64
}

export const counter = createState<Counter>({
    name: "counter",
    initialState: { value: 10 },
    reducers: {
        added: (state, delta: u64) => {
            state.value += delta
        }
    },
    extraReducers: {
        "metrics/sync": (state, amount: u64) => {
            state.value += amount
        }
    }
})

export const audit = createState<Audit>({
    name: "audit",
    initialState: { writes: 0, last_delta: 0 },
    extraReducers: {
        "metrics/sync": (state, amount: u64) => {
            state.writes += 1
            state.last_delta = amount
        }
    }
})

export const sync_both = createAction<u64>("metrics/sync")
`,
            'step.zx': `import { useDispatch, useState } from "std:state"

import { audit, counter, sync_both } from "./metrics.state"

export type Input = {
    op: u64,
    delta: u64
}

export type Output = {
    counter: u64,
    writes: u64,
    last_delta: u64
}

export default function (in: Input): Output {
    const [c, set_c] = useState(counter)
    const [a, set_a] = useState(audit)
    const { added } = useDispatch(counter)

    const dispatch = useDispatch()
    const items: u64[] = [c.value]

    if (in.op == 1) {
        if (in.delta > 2) {
            set_c(d => {
                d.value += 1
            })

            set_a(d => {
                d.writes += 1
            })
        }

        added(in.delta)
        dispatch(sync_both(in.delta * 2))

        const cond_bonus: u64 = in.delta > 2 ? 1 : 0
        const extra_writes: u64 = in.delta > 2 ? 1 : 0

        return {
            counter: c.value + cond_bonus + in.delta * 3,
            writes: a.writes + extra_writes + 1,
            last_delta: in.delta * 2
        }
    }

    if (in.op == 2) {
        set_c({ value: 999 })
        set_a({ writes: 888, last_delta: 777 })

        return {
            counter: items[1],
            writes: a.writes,
            last_delta: a.last_delta
        }
    }

    return {
        counter: c.value,
        writes: a.writes,
        last_delta: a.last_delta
    }
}
`,
            'main.rx': `<Module>
    <State from="metrics" as="m" />

    <Call fn="step" in={$in} />

    <Return value={$ctx.step} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon_path], project)

        const loaded = require(addon_path) as {
            execute: (input: { op: bigint; delta: bigint }) => {
                counter: bigint
                writes: bigint
                last_delta: bigint
            }
        }

        assert.deepEqual(loaded.execute({ op: 0n, delta: 0n }), {
            counter: 10n,
            writes: 0n,
            last_delta: 0n
        })

        // op=1, delta=5 (>2): conditional (+1, +1) + added(5) + sync_both(10) => counter=26, writes=2, last_delta=10
        assert.deepEqual(loaded.execute({ op: 1n, delta: 5n }), {
            counter: 26n,
            writes: 2n,
            last_delta: 10n
        })
        assert.deepEqual(loaded.execute({ op: 0n, delta: 0n }), {
            counter: 26n,
            writes: 2n,
            last_delta: 10n
        })

        // op=2: writes both slices then fails -> neither slice may commit
        assert.throws(() => loaded.execute({ op: 2n, delta: 0n }))
        assert.deepEqual(loaded.execute({ op: 0n, delta: 0n }), {
            counter: 26n,
            writes: 2n,
            last_delta: 10n
        })
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S1c runtime E2E: RX Transaction provides read-your-writes, atomic commit, and full rollback across Calls', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s1c-tx-'))
    const project = join(directory, 'project')
    const addon_path = join(directory, 'app.node')

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'ledger.state.zx': `import { createState } from "std:state"

export type Balance = {
    amount: u64
}

export type Log = {
    entries: u64,
    last: u64
}

export const balance = createState<Balance>({
    name: "balance",
    initialState: { amount: 100 },
    reducers: {
        credited: (state, delta: u64) => {
            state.amount += delta
        }
    }
})

export const log = createState<Log>({
    name: "log",
    initialState: { entries: 0, last: 0 }
})
`,
            'debit.zx': `import { useState } from "std:state"

import { balance } from "./ledger.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [b, set_b] = useState(balance)

    set_b(d => {
        d.amount += in
    })

    return b.amount + in
}
`,
            'record.zx': `import { useState } from "std:state"

import { balance, log } from "./ledger.state"

export type Input = {
    seen_balance: u64,
    should_fail: bool
}

export type Output = {
    seen: u64,
    read_your_writes: u64
}

export default function (in: Input): Output {
    const [b, _] = useState(balance)
    const [l, set_l] = useState(log)

    const items: u64[] = [b.amount]

    if (in.should_fail) {
        return {
            seen: items[1],
            read_your_writes: 0
        }
    }

    set_l({
        entries: l.entries + 1,
        last: b.amount
    })

    return {
        seen: in.seen_balance,
        read_your_writes: b.amount
    }
}
`,
            'snapshot.zx': `export type Input = {
    balance: u64,
    entries: u64,
    last: u64
}

export type Output = Input

export default function (in: Input): Output {
    return in
}
`,
            'main.rx': `<Module>
    <Args
        in={{
            delta: u64,
            fail: bool
        }}
        out={{
            seen: u64,
            ryws: u64,
            live_balance: u64,
            live_entries: u64,
            live_last: u64
        }}
    />

    <State from="ledger" as="l" />

    <Transaction>
        <Call fn="debit" in={$in.delta} />

        <Dispatch action="l.balance.credited" payload={5} />

        <Call
            fn="record"
            in={{
                seen_balance: $ctx.debit,
                should_fail: $in.fail
            }}
        />
    </Transaction>

    <Call
        fn="snapshot"
        in={{
            balance: $state.l.balance.amount,
            entries: $state.l.log.entries,
            last: $state.l.log.last
        }}
    />

    <Return
        value={{
            seen: $ctx.record.seen,
            ryws: $ctx.record.read_your_writes,
            live_balance: $ctx.snapshot.balance,
            live_entries: $ctx.snapshot.entries,
            live_last: $ctx.snapshot.last
        }}
    />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon_path], project)

        const loaded = require(addon_path) as {
            execute: (input: { delta: bigint; fail: boolean }) => {
                seen: bigint
                ryws: bigint
                live_balance: bigint
                live_entries: bigint
                live_last: bigint
            }
        }

        // First call commits atomically: debit +20 -> 120; Dispatch +5 -> 125; record reads 125 (read-your-writes)
        assert.deepEqual(loaded.execute({ delta: 20n, fail: false }), {
            seen: 120n,
            ryws: 125n,
            live_balance: 125n,
            live_entries: 1n,
            live_last: 125n
        })

        // Second call fails inside record after debit +50 & Dispatch +5: entire Transaction rolls back
        assert.throws(() => loaded.execute({ delta: 50n, fail: true }))

        // Third call sees pre-failure committed balance 125 and advances (+10 +5 -> 140) cleanly
        assert.deepEqual(loaded.execute({ delta: 10n, fail: false }), {
            seen: 135n,
            ryws: 140n,
            live_balance: 140n,
            live_entries: 2n,
            live_last: 140n
        })
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S1d runtime E2E: auto-rewritten absolute write accumulates across Calls and Transaction with rodata initialState', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s1d-rewrite-'))
    const project = join(directory, 'project')
    const addon_path = join(directory, 'app.node')

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'counter.state.zx': `import { createState } from "std:state"

export type Counter = {
    label: string,
    value: u64
}

export default createState<Counter>({
    name: "counter",
    initialState: {
        label: "init-rodata",
        value: 10
    }
})
`,
            'inc.zx': `import { useState } from "std:state"

import counter from "./counter.state"

export type Input = u64

export type Output = {
    label: string,
    value: u64
}

export default function (in: Input): Output {
    const [c, set_c] = useState(counter)

    set_c({
        label: c.label,
        value: c.value + in
    })

    return {
        label: c.label,
        value: c.value + in
    }
}
`,
            'bump.zx': `import { useState } from "std:state"

import counter from "./counter.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [c, set_c] = useState(counter)

    set_c({
        label: c.label,
        value: c.value + in
    })

    return c.value + in
}
`,
            'snapshot.zx': `export type Input = {
    label: string,
    value: u64
}

export type Output = Input

export default function (in: Input): Output {
    return in
}
`,
            'main.rx': `<Module>
    <Args in={u64} out={{ label: string, value: u64 }} />

    <State from="counter" as="c" />

    <Transaction>
        <Call fn="inc" in={$in} />
        <Call fn="bump" in={5} />
    </Transaction>

    <Call
        fn="snapshot"
        in={{
            label: $state.c.label,
            value: $state.c.value
        }}
    />

    <Return value={$ctx.snapshot} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon_path], project)

        const loaded = require(addon_path) as {
            execute: (input: bigint) => { label: string; value: bigint }
        }

        assert.deepEqual(loaded.execute(10n), { label: 'init-rodata', value: 25n })
        assert.deepEqual(loaded.execute(15n), { label: 'init-rodata', value: 45n })
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S1e runtime E2E: createAdapter manages normalized Map entities across Calls, Transaction, and parameterized selectById', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-state-s1e-'))

    try {
        const project = join(directory, 'app')
        const addon_path = join(directory, 'state_s1e.node')

        mkdirSync(project)

        writeProjectFiles(project, {
            'users.state.zx': `import { createAdapter, createState } from "std:state"

export type User = {
    id: string,
    name: string,
    score: u64
}

const usersAdapter = createAdapter<User>()

export const users = createState({
    name: "users",
    initialState: usersAdapter.getInitialState({ label: "roster" }),
    reducers: {
        add_one: usersAdapter.addOne,
        upsert_one: usersAdapter.upsertOne,
        remove_one: usersAdapter.removeOne
    }
})

export const {
    selectIds: select_ids,
    selectTotal: select_total,
    selectById: select_user_by_id
} = usersAdapter.getSelectors(users)
`,
            'add_user.zx': `import { useDispatch } from "std:state"

import { users } from "./users.state"

import type { User } from "./users.state"

export type Input = User

export type Output = void

export default function (in: Input): Output {
    const { add_one } = useDispatch(users)

    add_one(in)
}
`,
            'upsert_user.zx': `import { useDispatch, useSelector } from "std:state"

import { select_user_by_id, users } from "./users.state"

import type { User } from "./users.state"

export type Input = {
    fail_after: bool,
    user: User
}

export type Output = u64

export default function (in: Input): Output {
    const { upsert_one } = useDispatch(users)

    const prev = useSelector(select_user_by_id, in.user.id)
    const guard: u64[] = [0]

    upsert_one(in.user)

    if (in.fail_after) {
        return guard[1]
    }

    return prev.is_not_null ? prev.score : 0
}
`,
            'read_user.zx': `import { useSelector, useState } from "std:state"

import { select_ids, select_total, select_user_by_id, users } from "./users.state"

export type Input = string

export type Output = {
    label: string,
    total: u64,
    ids_count: u64,
    found_score?: u64
}

export default function (in: Input): Output {
    const [slice_snap, _] = useState(users)

    const total = useSelector(select_total)
    const ids = useSelector(select_ids)
    const found = useSelector(select_user_by_id, in)

    const found_score: u64? = match {
        found.is_not_null => found.score,
        _ => null
    }

    return {
        label: slice_snap.label,
        total,
        ids_count: ids.length,
        found_score
    }
}
`,
            'main.rx': `<Module>
    <Args
        in={{ fail_after: bool, target_id: string, added: { id: string, name: string, score: u64 }, upserted: { id: string, name: string, score: u64 } }}
        out={{ label: string, total: u64, ids_count: u64, found_score?: u64 }}
    />

    <State from="users" as="u" />

    <Transaction>
        <Call fn="add_user" in={$in.added} />
        <Call fn="upsert_user" in={{ fail_after: $in.fail_after, user: $in.upserted }} />
    </Transaction>

    <Call fn="read_user" in={$in.target_id} />

    <Return value={$ctx.read_user} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon_path], project)

        const loaded = require(addon_path) as {
            execute: (input: {
                fail_after: boolean
                target_id: string
                added: { id: string; name: string; score: bigint }
                upserted: { id: string; name: string; score: bigint }
            }) => {
                label: string
                total: bigint
                ids_count: bigint
                found_score?: bigint
            }
        }

        // First call succeeds: transaction inserts "u1" then upserts "u1" score to 50
        assert.deepEqual(
            loaded.execute({
                fail_after: false,
                target_id: 'u1',
                added: { id: 'u1', name: 'Alice', score: 10n },
                upserted: { id: 'u1', name: 'Alice', score: 50n }
            }),
            { label: 'roster', total: 1n, ids_count: 1n, found_score: 50n }
        )

        // Second call fails inside Transaction: rolls back both add_user("u2") and upsert_user
        assert.throws(() =>
            loaded.execute({
                fail_after: true,
                target_id: 'u2',
                added: { id: 'u2', name: 'Bob', score: 20n },
                upserted: { id: 'u1', name: 'Alice', score: 99n }
            })
        )

        // Third call readsCommitted state: "u2" is absent, "u1" still 50n; upsert "u2" succeeds
        assert.deepEqual(
            loaded.execute({
                fail_after: false,
                target_id: 'u1',
                added: { id: 'u2', name: 'Bob', score: 30n },
                upserted: { id: 'u2', name: 'Bob', score: 40n }
            }),
            { label: 'roster', total: 2n, ids_count: 2n, found_score: 50n }
        )
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S1f-1 runtime E2E: RX Dispatch updates State atomically standalone and rolls back inside Transaction on failure', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-state-s1f1-'))

    try {
        const project = join(directory, 'app')
        const addon_path = join(directory, 'state_s1f1.node')

        mkdirSync(project)

        writeProjectFiles(project, {
            'cart.state.zx': `import { createState } from "std:state"

export type Item = {
    name: string,
    qty: u64
}

export type Cart = {
    items: Item[],
    total_qty: u64
}

export const cart = createState<Cart>({
    name: "cart",
    initialState: {
        items: [],
        total_qty: 0
    },
    reducers: {
        added: (state, item: Item) => {
            const [next, _] = state.items.push(item)
            state.items = next
            state.total_qty += item.qty
        },
        reset: state => {
            state.items = []
            state.total_qty = 0
        }
    }
})
`,
            'guard.zx': `export type Input = bool

export type Output = bool

export default function (in: Input): Output {
    const probes: u64[] = [1]

    if (in) {
        return probes[1] == 0
    }

    return true
}
`,
            'read.zx': `import { useState } from "std:state"

import { cart } from "./cart.state"

export type Input = u64

export type Output = {
    count: u64,
    total_qty: u64
}

export default function (in: Input): Output {
    const [snap, _] = useState(cart)

    return {
        count: snap.items.length,
        total_qty: snap.total_qty + (in * 0)
    }
}
`,
            'main.rx': `<Module>
    <Args
        in={{ name: string, qty: u64, fail_tx: bool, reset_first: bool }}
        out={{ count: u64, total_qty: u64 }}
    />

    <State from="cart" as="c" />

    <If on={$in.reset_first}>
        <Dispatch action="c.cart.reset" />
    </If>

    <Dispatch action="c.cart.added" payload={{ name: $in.name, qty: $in.qty }} />

    <Transaction>
        <Dispatch action="c.cart.added" payload={{ name: "bonus", qty: 10 }} />
        <Call fn="guard" in={$in.fail_tx} />
    </Transaction>

    <Call fn="read" in={$in.qty} />

    <Return value={$ctx.read} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon_path], project)

        const loaded = require(addon_path) as {
            execute: (input: { name: string; qty: bigint; fail_tx: boolean; reset_first: boolean }) => {
                count: bigint
                total_qty: bigint
            }
        }

        // First call: standalone Dispatch adds 2 + Transaction Dispatch adds 10 => count 2, total_qty 12
        assert.deepEqual(loaded.execute({ name: 'apple', qty: 2n, fail_tx: false, reset_first: false }), {
            count: 2n,
            total_qty: 12n
        })

        // Second call: standalone Dispatch adds 5 (committed before Transaction), then Transaction fails and rolls back bonus (+10)
        assert.throws(() => loaded.execute({ name: 'pear', qty: 5n, fail_tx: true, reset_first: false }))

        // Third call reads standalone commit (count 3, qty 17) + adds 1 + bonus 10 => count 5, total_qty 28
        assert.deepEqual(loaded.execute({ name: 'plum', qty: 1n, fail_tx: false, reset_first: false }), {
            count: 5n,
            total_qty: 28n
        })

        // Fourth call resets via payloadless Dispatch, then adds 3 + bonus 10 => count 2, total_qty 13
        assert.deepEqual(loaded.execute({ name: 'fig', qty: 3n, fail_tx: false, reset_first: true }), {
            count: 2n,
            total_qty: 13n
        })
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S1f-2 runtime E2E: ZX useState updater, auto-rewritten setState, useDispatch, and Transaction rollback run atomically via commitApplyFn', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-state-s1f2-'))

    try {
        const project = join(directory, 'app')
        const addon_path = join(directory, 'state_s1f2.node')

        mkdirSync(project)

        writeProjectFiles(project, {
            'metrics.state.zx': `import { createState } from "std:state"

export type Counter = {
    count: u64,
    tags: string[]
}

export type Audit = {
    writes: u64,
    last_tag: string
}

export const counter = createState<Counter>({
    name: "counter",
    initialState: {
        count: 0,
        tags: []
    },
    reducers: {
        bumped: (state, delta: u64) => {
            state.count += delta
        }
    }
})

export const audit = createState<Audit>({
    name: "audit",
    initialState: {
        writes: 0,
        last_tag: ""
    }
})
`,
            'apply_hooks.zx': `import { useDispatch, useState } from "std:state"

import { audit, counter } from "./metrics.state"

export type Input = {
    delta: u64,
    tag: string,
    should_fail: bool
}

export type Output = {
    seen_count: u64,
    writes: u64
}

export default function (in: Input): Output {
    const [c, set_c] = useState(counter)
    const [a, set_a] = useState(audit)
    const { bumped } = useDispatch(counter)

    const guard: u64[] = [c.count]

    set_c(d => {
        const [tags, _] = d.tags.push(in.tag)

        d.tags = tags
        d.count += in.delta
    })

    set_a({
        writes: a.writes + 1,
        last_tag: in.tag
    })

    bumped(in.delta * 2)

    if (in.should_fail) {
        return {
            seen_count: guard[1],
            writes: 0
        }
    }

    return {
        seen_count: c.count + in.delta * 3,
        writes: a.writes + 1
    }
}
`,
            'tx_apply_hooks.zx': `import { useDispatch, useState } from "std:state"

import { audit, counter } from "./metrics.state"

export type Input = {
    delta: u64,
    tag: string,
    should_fail: bool
}

export type Output = {
    seen_count: u64,
    writes: u64
}

export default function (in: Input): Output {
    const [c, set_c] = useState(counter)
    const [a, set_a] = useState(audit)
    const { bumped } = useDispatch(counter)

    const guard: u64[] = [c.count]

    set_c(d => {
        const [tags, _] = d.tags.push(in.tag)

        d.tags = tags
        d.count += in.delta
    })

    set_a({
        writes: a.writes + 1,
        last_tag: in.tag
    })

    bumped(in.delta * 2)

    if (in.should_fail) {
        return {
            seen_count: guard[1],
            writes: 0
        }
    }

    return {
        seen_count: c.count + in.delta * 3,
        writes: a.writes + 1
    }
}
`,
            'read.zx': `import { useState } from "std:state"

import { audit, counter } from "./metrics.state"

export type Input = u64

export type Output = {
    count: u64,
    tag_count: u64,
    writes: u64,
    last_tag: string
}

export default function (in: Input): Output {
    const [c] = useState(counter)
    const [a] = useState(audit)

    return {
        count: c.count + (in * 0),
        tag_count: c.tags.length,
        writes: a.writes,
        last_tag: a.last_tag
    }
}
`,
            'main.rx': `<Module>
    <Args
        in={{ delta: u64, tag: string, fail_tx: bool }}
        out={{ count: u64, tag_count: u64, writes: u64, last_tag: string }}
    />

    <State from="metrics" as="m" />

    <Call fn="apply_hooks" in={{ delta: $in.delta, tag: $in.tag, should_fail: false }} />

    <Transaction>
        <Call fn="tx_apply_hooks" in={{ delta: 10, tag: "tx", should_fail: $in.fail_tx }} />
    </Transaction>

    <Call fn="read" in={0} />

    <Return value={$ctx.read} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon_path], project)

        const loaded = require(addon_path) as {
            execute: (input: { delta: bigint; tag: string; fail_tx: boolean }) => {
                count: bigint
                tag_count: bigint
                writes: bigint
                last_tag: string
            }
        }

        // First call: standalone (+3*2=6, tag "alpha") + Transaction (+3*10=30, tag "tx") => count 36, tag_count 2, writes 2, last_tag "tx"
        assert.deepEqual(loaded.execute({ delta: 2n, tag: 'alpha', fail_tx: false }), {
            count: 36n,
            tag_count: 2n,
            writes: 2n,
            last_tag: 'tx'
        })

        // Second call: standalone commits (+3*3=9 => 45, tag "beta", writes 3), Transaction fails and rolls back (+30, tag "tx")
        assert.throws(() => loaded.execute({ delta: 3n, tag: 'beta', fail_tx: true }))

        // Third call: starts from persisted standalone commit (45, 3, 3) + adds standalone (+3*1=3, "gamma") + Transaction (+30, "tx")
        assert.deepEqual(loaded.execute({ delta: 1n, tag: 'gamma', fail_tx: false }), {
            count: 78n,
            tag_count: 5n,
            writes: 5n,
            last_tag: 'tx'
        })
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S2a runtime E2E: direct Effect Module std:time and std:fs alongside State in mixed RX/ZX', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s2a-caps-'))
    const project = join(directory, 'project')
    const execution = join(directory, 'run')
    const target_file = join(execution, 'cap_note.txt')
    const application = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')

    try {
        mkdirSync(project)
        mkdirSync(execution)

        writeProjectFiles(project, {
            'metrics.state.zx': `import { createState } from "std:state"

export type Metrics = {
    count: u64,
    last_ts: u64
}

export const metrics = createState<Metrics>({
    name: "metrics",
    initialState: {
        count: 0,
        last_ts: 0
    }
})
`,
            'fs_helper.zx': `import fs from "std:fs"

export type Input = {
    path: string,
    content: string
}

export type Output = string

export default function (in: Input): Output {
    fs.writeText({ path: in.path, text: in.content })

    return fs.readText({ path: in.path, max_bytes: 4096 })
}
`,
            'handler.zx': `import { useState } from "std:state"
import clock from "std:time"

import writeAndRead from "./fs_helper"
import { metrics } from "./metrics.state"

export type Input = {
    file_path: string,
    content: string
}

export type Output = {
    text: string,
    mono_positive: bool,
    unix_positive: bool,
    count: u64
}

export default function (in: Input): Output {
    const [m, set_m] = useState(metrics)

    const mono = clock.monotonicNs()
    const unix = clock.nowUnixNs()
    const text = writeAndRead({ path: in.file_path, content: in.content })

    set_m(d => {
        d.count += 1
        d.last_ts = mono
    })

    return {
        text,
        mono_positive: mono > 0,
        unix_positive: unix > 0,
        count: m.count + 1
    }
}
`,
            'main.rx': `<Module>
    <Args
        in={{ file_path: string, content: string }}
        out={{ text: string, mono_positive: bool, unix_positive: bool, count: u64 }}
    />

    <State from="metrics" as="m" />

    <Call fn="handler" in={$in} />

    <Return value={$ctx.handler} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--out', application], project)

        const payload = JSON.stringify({ file_path: target_file, content: 'hello-s2a-capability' })
        const parsed = JSON.parse(runCommand(application, [payload], execution)) as {
            text: string
            mono_positive: boolean
            unix_positive: boolean
            count: number
        }

        assert.deepEqual(parsed, {
            text: 'hello-s2a-capability',
            mono_positive: true,
            unix_positive: true,
            count: 1
        })
        assert.equal(readFileSync(target_file, 'utf8'), 'hello-s2a-capability')
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S2b runtime E2E: compiled --mode lib package propagates effect rows across .zxcir without library sources and rejects uses syntax', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s2b-lib-'))
    const lib_src = join(directory, 'lib-src')
    const published = join(directory, 'published')
    const consumer = join(directory, 'consumer')
    const lib_pkg = join(consumer, 'pkgs', 'cap-lib')
    const execution = join(directory, 'run')
    const target_file = join(execution, 'lib_note.txt')
    const application = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')

    try {
        mkdirSync(lib_src)
        mkdirSync(execution)

        writeProjectFiles(lib_src, {
            'pkg.yaml': `name: cap-lib
version: 1.0.0
exports:
  ./clock_lib: clock_lib.zx
  ./fs_reader: fs_reader.zx
`,
            'clock_lib.zx': `import clock from "std:time"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    return clock.monotonicNs()
}
`,
            'fs_reader.zx': `import fs from "std:fs"

export type Input = {
    path: string
}

export type Output = string

export default function (in: Input): Output {
    return fs.readText({ path: in.path, max_bytes: 4096 })
}
`
        })

        runCommand(compiler, ['build', 'pkg.yaml', '--mode', 'lib', '--out', published], lib_src)

        mkdirSync(join(consumer, 'pkgs'), { recursive: true })
        cpSync(published, lib_pkg, { recursive: true })
        rmSync(lib_src, { recursive: true, force: true })
        rmSync(published, { recursive: true, force: true })

        writeProjectFiles(consumer, {
            'pkg.yaml': `name: cap-consumer
version: 1.0.0
exports:
  .: main.zx
workspace:
  packages:
    - pkgs/*
dependencies:
  cap-lib: workspace:*
`,
            'bad_uses_entry.rx':
                '<Module>\n    <Call fn="bad_uses" in={$in} />\n\n    <Return value={$ctx.bad_uses} />\n</Module>\n',
            'bad_uses.zx': `import readClock from "cap-lib/clock_lib"
import readFromLib from "cap-lib/fs_reader"

export type Input = string

export type Output = {
    ts: u64,
    text: string
}

export default function (in: Input): Output uses { fs, clock } {
    return {
        ts: readClock(),
        text: readFromLib({ path: in })
    }
}
`,
            'main_entry.rx':
                '<Module>\n    <Call fn="main" in={$in} />\n\n    <Return value={$ctx.main} />\n</Module>\n',
            'main.zx': `import readClock from "cap-lib/clock_lib"
import readFromLib from "cap-lib/fs_reader"

export type Input = string

export type Output = {
    ts: u64,
    text: string
}

export default function (in: Input): Output {
    return {
        ts: readClock(),
        text: readFromLib({ path: in })
    }
}
`
        })

        const bad_uses = spawnSync(
            compiler,
            ['build', 'bad_uses_entry.rx', '--mode', 'app', '--out', join(directory, 'bad-app')],
            {
                cwd: consumer,
                encoding: 'utf8',
                timeout: 180_000
            }
        )

        assert.ifError(bad_uses.error)
        assert.equal(bad_uses.signal, null)
        assert.notEqual(bad_uses.status, 0)
        assert.match(bad_uses.stderr + bad_uses.stdout, /syntax|\{/i)

        runCommand(
            compiler,
            ['build', 'main_entry.rx', '--mode', 'app', '--optimize', 'small', '--out', application],
            consumer
        )

        writeFileSync(target_file, 'hello-s2b-lib')

        const parsed = JSON.parse(runCommand(application, [JSON.stringify(target_file)], execution)) as {
            ts: number
            text: string
        }

        assert.equal(parsed.text, 'hello-s2b-lib')
        assert.ok(parsed.ts > 0)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S2c runtime E2E: custom use_fs_clock hook and expanded std capability hooks', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s2c-caps-'))
    const project = join(directory, 'project')
    const execution = join(directory, 'run')
    const target_file = join(execution, 'blake3_note.txt')
    const application = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')

    try {
        mkdirSync(project)
        mkdirSync(execution)

        writeProjectFiles(project, {
            'read_clock_text.zx': `import fs from "std:fs"
import clock from "std:time"

export type Input = string

export type Output = {
    text: string,
    mono: u64
}

export default function (in: Input): Output {
    return {
        text: fs.readText({ path: in, max_bytes: 4096 }),
        mono: clock.monotonicNs()
    }
}
`,
            'main_entry.rx':
                '<Module>\n    <Call fn="main" in={$in} />\n\n    <Return value={$ctx.main} />\n</Module>\n',
            'main.zx': `import b3 from "std:crypto/blake3"
import { blake3FinalHex, blake3Init } from "std:crypto/blake3"
import encoding from "std:encoding"
import log from "std:log"
import proc from "std:process"
import rng from "std:random"

import readClockText from "./read_clock_text"

export type Input = string

export type Output = {
    text: string,
    mono_positive: bool,
    env_val: string,
    cwd_non_empty: bool,
    uuid_len: u64,
    rand_len: u64,
    digest: string
}

export default function (in: Input): Output {
    const { text, mono } = readClockText(in)

    log.debug("cap-debug")
    log.info("cap-info")
    log.warn("cap-warn")
    log.error("cap-error")

    const env_val = proc.getEnv("ZXC_CAP_TEST_ENV") ?? "missing"
    const cwd = proc.cwd()
    const uuid = rng.randomUuidV4()
    const rand = rng.randomBytes(16)
    const st0 = blake3Init("".bytes)

    const st1 = b3.blake3UpdateFile({
        state: st0,
        path: in,
        size: text.bytes.length,
        prefix: null
    })

    const digest = encoding.decodeUtf8(blake3FinalHex(st1))

    return {
        text,
        mono_positive: mono > 0,
        env_val,
        cwd_non_empty: cwd.length > 0,
        uuid_len: uuid.length,
        rand_len: rand.length,
        digest
    }
}
`
        })

        runCommand(
            compiler,
            ['build', 'main_entry.rx', '--mode', 'app', '--optimize', 'small', '--out', application],
            project
        )

        writeFileSync(target_file, 'hello-s2c-blake3')

        const result = spawnSync(application, [JSON.stringify(target_file)], {
            cwd: execution,
            encoding: 'utf8',
            timeout: 180_000,
            env: {
                ...process.env,
                ZXC_CAP_TEST_ENV: 'cap-env-ok'
            }
        })

        assert.ifError(result.error)
        assert.equal(result.signal, null, result.stderr)
        assert.equal(result.status, 0, result.stderr)

        const parsed = JSON.parse(result.stdout) as {
            text: string
            mono_positive: boolean
            env_val: string
            cwd_non_empty: boolean
            uuid_len: number
            rand_len: number
            digest: string
        }

        assert.equal(parsed.text, 'hello-s2c-blake3')
        assert.equal(parsed.mono_positive, true)
        assert.equal(parsed.env_val, 'cap-env-ok')
        assert.equal(parsed.cwd_non_empty, true)
        assert.equal(parsed.uuid_len, 36)
        assert.equal(parsed.rand_len, 16)
        assert.match(parsed.digest, /^[0-9a-f]{64}$/)
        assert.match(result.stderr, /\[INFO\] cap-info/)
        assert.match(result.stderr, /\[ERROR\] cap-error/)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S2d-1 runtime E2E: createContext default fallback, Provider override, multi-level forwarding, shadowing, custom hook, useState, and Parallel', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s2d1-ctx-'))
    const project = join(directory, 'project')
    const execution = join(directory, 'run')
    const application = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')

    mkdirSync(execution, { recursive: true })

    try {
        writeProjectFiles(project, {
            'theme.state.zx': `import { createContext } from "std:state"

export default createContext<string>("light")
`,
            'pricing.state.zx': `import { createContext, createState } from "std:state"

export type Rules = {
    tax_bps: u64,
    vip_discount: u64
}

export type Ledger = {
    total: u64
}

export const rules = createContext<Rules>()

export const ledger = createState<Ledger>({
    name: "ledger",
    initialState: { total: 100 },
    reducers: {
        added: (state, delta: u64) => {
            state.total += delta
        }
    }
})
`,
            'helper.zx': `import { useContext } from "std:state"

import { rules } from "./pricing.state"
import theme from "./theme.state"

export type Input = void

export type Output = {
    theme_name: string,
    net_tax: u64
}

export default function (in: Input): Output {
    const t = useContext(theme)
    const r = useContext(rules)

    return {
        theme_name: t,
        net_tax: r.tax_bps - r.vip_discount
    }
}
`,
            'helper_step.zx': `import helper from "./helper"

export type Input = u64

export type Output = {
    theme_name: string,
    net_tax: u64
}

export default function (in: Input): Output {
    return helper()
}
`,
            'par_helper_step.zx': `import helper from "./helper"

export type Input = u64

export type Output = {
    theme_name: string,
    net_tax: u64
}

export default function (in: Input): Output {
    return helper()
}
`,
            'use_quote.zx': `import { useContext } from "std:state"

import helper from "./helper"
import { rules } from "./pricing.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const r = useContext(rules)
    const h = helper()

    return in + h.net_tax + r.vip_discount
}
`,
            'commit_order.zx': `import { useContext, useState } from "std:state"

import { ledger, rules } from "./pricing.state"
import theme from "./theme.state"
import useQuote from "./use_quote"

export type Input = u64

export type Output = {
    quoted: u64,
    after_total: u64,
    theme_seen: string
}

export default function (in: Input): Output {
    const [snap, set_ledger] = useState(ledger)

    const t = useContext(theme)
    const r = useContext(rules)
    const quoted = useQuote(in)

    set_ledger(draft => {
        draft.total += quoted + r.tax_bps
    })

    return {
        quoted,
        after_total: snap.total + quoted + r.tax_bps,
        theme_seen: t
    }
}
`,
            'default_check.rx': `<Module>
    <Call fn="helper_step" in={0} />
    <Return value={$ctx.helper_step} />
</Module>
`,
            'mid.rx': `<Module>
    <Call fn="helper_step" in={0} />
    <Return value={$ctx.helper_step} />
</Module>
`,
            'branch_check.rx': `<Module>
    <If on={$in}>
        <Provider context="theme" value="inner-crimson" />
        <Call fn="helper_step" in={0} />
        <Return value={$ctx.helper_step} />
        <Else>
            <Call fn="helper_step" in={0} />
            <Return value={$ctx.helper_step} />
        </Else>
    </If>
</Module>
`,
            'main.rx': `<Module>
    <State from="pricing" as="pricing" />
    <Provider context="pricing.rules" value={{ tax_bps: 300, vip_discount: 20 }} />
    <Call module="default_check.rx" />
    <Provider context="theme" value="outer-slate" />
    <Call module="mid.rx" />
    <Call module="branch_check.rx" in={$in.override_inner} />
    <Call fn="helper_step" in={0} />
    <Parallel>
        <Task name="par_helper">
            <Call fn="par_helper_step" in={0} />
            <Return value={$ctx.par_helper_step} />
        </Task>
        <Task name="par_quote">
            <Call fn="use_quote" in={$in.base} />
            <Return value={$ctx.use_quote} />
        </Task>
    </Parallel>
    <Call fn="commit_order" in={$ctx.task.par_quote} />
    <Return value={{
        default_theme: $ctx.default_check.theme_name,
        outer_mid_theme: $ctx.mid.theme_name,
        outer_mid_tax: $ctx.mid.net_tax,
        branch_theme: $ctx.branch_check.theme_name,
        restored_theme: $ctx.helper_step.theme_name,
        par_tax: $ctx.task.par_helper.net_tax,
        par_quote: $ctx.task.par_quote,
        committed_quoted: $ctx.commit_order.quoted,
        committed_total: $ctx.commit_order.after_total,
        committed_theme: $ctx.commit_order.theme_seen
    }} />
</Module>
`
        })

        runCommand(
            compiler,
            ['build', 'main.rx', '--mode', 'app', '--optimize', 'small', '--out', application],
            project
        )

        const result = spawnSync(application, [JSON.stringify({ override_inner: true, base: 50 })], {
            cwd: execution,
            encoding: 'utf8',
            timeout: 180_000
        })

        assert.ifError(result.error)
        assert.equal(result.signal, null, result.stderr)
        assert.equal(result.status, 0, result.stderr)

        const parsed = JSON.parse(result.stdout) as {
            default_theme: string
            outer_mid_theme: string
            outer_mid_tax: number
            branch_theme: string
            restored_theme: string
            par_tax: number
            par_quote: number
            committed_quoted: number
            committed_total: number
            committed_theme: string
        }

        assert.equal(parsed.default_theme, 'light')
        assert.equal(parsed.outer_mid_theme, 'outer-slate')
        assert.equal(parsed.outer_mid_tax, 280)
        assert.equal(parsed.branch_theme, 'inner-crimson')
        assert.equal(parsed.restored_theme, 'outer-slate')
        assert.equal(parsed.par_tax, 280)
        assert.equal(parsed.par_quote, 350)
        assert.equal(parsed.committed_quoted, 650)
        assert.equal(parsed.committed_total, 1050)
        assert.equal(parsed.committed_theme, 'outer-slate')
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S2d-2 runtime E2E: Provider capability injects mock Clock across direct call, multi-level forwarding, If shadowing, custom hook, capability field, Parallel, and useContext', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zx-s2d2-runtime-'))

    try {
        const project = join(directory, 'project')
        const execution = join(directory, 'execution')
        const application = join(directory, 'app')

        mkdirSync(execution, { recursive: true })
        writeProjectFiles(project, {
            'theme.state.zx': `import { createContext } from "std:state"

export default createContext<u64>(10)
`,
            'test/mono_a.zx': `export type Input = void

export type Output = u64

export default function (in: Input): Output {
    return 1000
}
`,
            'test/mono_b.zx': `export type Input = void

export type Output = u64

export default function (in: Input): Output {
    return 5000
}
`,
            'test/unix_a.zx': `export type Input = void

export type Output = i64

export default function (in: Input): Output {
    return 9000
}
`,
            'test/sleep_noop.zx': `export type Input = u64

export type Output = void

export default function (in: Input): Output {
    if (in > 0) {
        return
    }
}
`,
            'test/fixed_clock_a.zx': `export { default as monotonicNs } from "./mono_a"
export { default as sleepMs } from "./sleep_noop"
export { default as nowUnixNs } from "./unix_a"
`,
            'test/fixed_clock_b.zx': `export { default as monotonicNs } from "./mono_b"
export { default as sleepMs } from "./sleep_noop"
export { default as nowUnixNs } from "./unix_a"
`,
            'use_now.zx': `import clock from "std:time"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    return clock.monotonicNs()
}
`,
            'read_field.zx': `import clock from "std:time"

export type Input = {
    bias: u64
}

export type Output = u64

export default function (in: Input): Output {
    return clock.monotonicNs() + in.bias
}
`,
            'read_time.zx': `import { useContext } from "std:state"

import readField from "./read_field"
import theme from "./theme.state"
import useNow from "./use_now"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const bias = useContext(theme)
    const a = useNow()
    const b = readField({ bias: bias + in })

    return a + b
}
`,
            'pure_math.zx': `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in * 2 + 1
}
`,
            'direct.rx': `<Module>
    <Call fn="read_time" in={$in} />
    <Return value={$ctx.read_time} />
</Module>
`,
            'checkout.rx': `<Module>
    <Call fn="read_time" in={$in} />
    <Call fn="pure_math" in={$ctx.read_time} />
    <Return value={$ctx.pure_math} />
</Module>
`,
            'branch.rx': `<Module>
    <If on={$in}>
        <Provider capability="clock" with="test/fixed_clock_b" />
        <Call fn="read_time" in={3} />
        <Return value={$ctx.read_time} />
        <Else>
            <Call fn="read_time" in={3} />
            <Return value={$ctx.read_time} />
        </Else>
    </If>
</Module>
`,
            'main.rx': `<Module>
    <Provider context="theme" value={100} />
    <Provider capability="clock" with="test/fixed_clock_a" />
    <Call module="direct.rx" in={1} />
    <Call module="checkout.rx" in={2} />
    <Call module="branch.rx" in={$in.override_inner} />
    <Parallel>
        <Task name="p_cap">
            <Call fn="read_time" in={4} />
            <Return value={$ctx.read_time} />
        </Task>
        <Task name="p_pure">
            <Call fn="pure_math" in={5} />
            <Return value={$ctx.pure_math} />
        </Task>
    </Parallel>
    <Call fn="read_time" in={6} />
    <Return value={{
        direct: $ctx.direct,
        forwarded: $ctx.checkout,
        branched: $ctx.branch,
        par_cap: $ctx.task.p_cap,
        par_pure: $ctx.task.p_pure,
        restored: $ctx.read_time
    }} />
</Module>
`
        })

        runCommand(
            compiler,
            ['build', 'main.rx', '--mode', 'app', '--optimize', 'small', '--out', application],
            project
        )

        const result = spawnSync(application, [JSON.stringify({ override_inner: true })], {
            cwd: execution,
            encoding: 'utf8',
            timeout: 180_000
        })

        assert.ifError(result.error)
        assert.equal(result.signal, null, result.stderr)
        assert.equal(result.status, 0, result.stderr)

        const parsed = JSON.parse(result.stdout) as {
            direct: number
            forwarded: number
            branched: number
            par_cap: number
            par_pure: number
            restored: number
        }

        // read_time(x) under clock_a + theme=100: 1000 + (1000 + 100 + x) = 2100 + x
        // read_time(3) under clock_b + theme=100: 5000 + (5000 + 100 + 3) = 10103
        assert.equal(parsed.direct, 2101)
        assert.equal(parsed.forwarded, 2102 * 2 + 1)
        assert.equal(parsed.branched, 10103)
        assert.equal(parsed.par_cap, 2104)
        assert.equal(parsed.par_pure, 11)
        assert.equal(parsed.restored, 2106)

        const elseResult = spawnSync(application, [JSON.stringify({ override_inner: false })], {
            cwd: execution,
            encoding: 'utf8',
            timeout: 180_000
        })

        assert.ifError(elseResult.error)
        assert.equal(elseResult.signal, null, elseResult.stderr)
        assert.equal(elseResult.status, 0, elseResult.stderr)

        const elseParsed = JSON.parse(elseResult.stdout) as { branched: number }

        assert.equal(elseParsed.branched, 2103)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S2-multi-root-a runtime E2E: configureState + Provider state isolates roots across useState, Dispatch, forwarded sub-flows, If shadowing, default root, and Transaction rollback', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zx-s2-multiroot-runtime-'))

    try {
        const project = join(directory, 'project')
        const addon_path = join(directory, 'app.node')

        writeProjectFiles(project, {
            'counter.state.zx': `import { createState } from "std:state"

export type Counter = {
    count: u64
}

export const counter = createState<Counter>({
    name: "counter",
    initialState: { count: 10 },
    reducers: {
        bumped: (state, delta: u64) => {
            state.count += delta
        }
    }
})
`,
            'telemetry.state.zx': `import { createState } from "std:state"

export type Telemetry = {
    hits: u64
}

export default createState<Telemetry>({
    name: "telemetry",
    initialState: { hits: 100 },
    reducers: {}
})
`,
            'legacy.state.zx': `import { createState } from "std:state"

export type Legacy = {
    ticks: u64
}

export default createState<Legacy>({
    name: "legacy",
    initialState: { ticks: 5 },
    reducers: {}
})
`,
            'roots.state.zx': `import { configureState } from "std:state"

import { counter } from "./counter.state"
import telemetry from "./telemetry.state"

export const root_a = configureState({ slices: [counter] })
export const root_b = configureState({ slices: [counter] })
export const metrics_root = configureState({ slices: [telemetry] })
`,
            'inc_counter.zx': `import { useState } from "std:state"

import { counter } from "./counter.state"

export type Input = {
    delta: u64,
    abort: bool
}

export type Output = u64

export default function (in: Input): Output {
    const [snap, set_counter] = useState(counter)

    set_counter(draft => {
        draft.count += in.delta
    })

    const guard_items: u64[] = [snap.count]

    if (in.abort) {
        return guard_items[1]
    }

    return snap.count + in.delta
}
`,
            'bump_metrics.zx': `import { useState } from "std:state"

import telemetry from "./telemetry.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [snap, set_telemetry] = useState(telemetry)

    set_telemetry(draft => {
        draft.hits += in
    })

    return snap.hits + in
}
`,
            'bump_legacy.zx': `import { useState } from "std:state"

import legacy from "./legacy.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [snap, set_legacy] = useState(legacy)

    set_legacy(draft => {
        draft.ticks += in
    })

    return snap.ticks + in
}
`,
            'sub_inc.rx': `<Module>
    <State from="counter" as="counter" />
    <Call fn="inc_counter" in={{ delta: $in, abort: false }} />
    <Return value={$ctx.inc_counter} />
</Module>
`,
            'shadow_branch.rx': `<Module>
    <State from="counter" as="counter" />
    <State from="roots" as="roots" />
    <If on={$in}>
        <Provider state={roots.root_b} />
        <Call fn="inc_counter" in={{ delta: 20, abort: false }} />
        <Return value={$ctx.inc_counter} />
        <Else>
            <Call fn="inc_counter" in={{ delta: 1, abort: false }} />
            <Return value={$ctx.inc_counter} />
        </Else>
    </If>
</Module>
`,
            'run_a.rx': `<Module>
    <State from="counter" as="counter" />
    <State from="roots" as="roots" />
    <Provider state={roots.root_a} />
    <Dispatch action="counter.counter.bumped" payload={5} />
    <Call module="sub_inc.rx" in={$in} />
    <Return value={$ctx.sub_inc} />
</Module>
`,
            'run_b.rx': `<Module>
    <State from="counter" as="counter" />
    <State from="roots" as="roots" />
    <Provider state="roots.root_b" />
    <Call fn="inc_counter" in={{ delta: $in, abort: false }} />
    <Return value={$ctx.inc_counter} />
</Module>
`,
            'main.rx': `<Module>
    <Args
        in={{
            abort_txn: bool
        }}
        out={{
            root_a_after_sub: u64,
            root_b_isolated: u64,
            metrics_single: u64,
            legacy_default: u64,
            shadow_b: u64,
            root_a_live: u64
        }}
    />
    <State from="counter" as="counter" />
    <State from="telemetry" as="telemetry" />
    <State from="legacy" as="legacy" />
    <State from="roots" as="roots" />
    <Call module="run_a.rx" in={7} />
    <Call module="run_b.rx" in={2} />
    <Call fn="bump_metrics" in={9} />
    <Call fn="bump_legacy" in={4} />
    <Provider state={roots.root_a} />
    <Call module="shadow_branch.rx" in={true} />
    <Transaction>
        <Call module="sub_inc.rx" in={500} />
        <Call fn="inc_counter" in={{ delta: 1, abort: $in.abort_txn }} />
    </Transaction>
    <Return value={{
        root_a_after_sub: $ctx.run_a,
        root_b_isolated: $ctx.run_b,
        metrics_single: $ctx.bump_metrics,
        legacy_default: $ctx.bump_legacy,
        shadow_b: $ctx.shadow_branch,
        root_a_live: $ctx.inc_counter
    }} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon_path], project)

        const loaded = require(addon_path) as {
            execute: (input: { abort_txn: boolean }) => {
                root_a_after_sub: bigint
                root_b_isolated: bigint
                metrics_single: bigint
                legacy_default: bigint
                shadow_b: bigint
                root_a_live: bigint
            }
        }

        // First call:
        // root_a: 10 + Dispatch(5) + sub_inc(7) = 22; Transaction adds +500 + 1 = 523
        // root_b: isolated from root_a! 10 + 2 = 12; shadow_branch switches into root_b: 12 + 20 = 32
        // metrics_root (single owner): 100 + 9 = 109
        // legacy (unowned): 5 + 4 = 9
        assert.deepEqual(loaded.execute({ abort_txn: false }), {
            root_a_after_sub: 22n,
            root_b_isolated: 12n,
            metrics_single: 109n,
            legacy_default: 9n,
            shadow_b: 32n,
            root_a_live: 523n
        })

        // Second call aborts inside Transaction after +5 +7 +500 on root_a, +2 +20 on root_b, etc.:
        assert.throws(() => loaded.execute({ abort_txn: true }))

        // Third call sees ALL roots rolled back cleanly from committed call 1 (wait: standalone commits BEFORE Transaction stay committed? Wait - here run_a/run_b/metrics/legacy ran BEFORE <Transaction>, so standalone commits before <Transaction> committed, and ONLY the <Transaction> (+500, +1) rolled back!):
        // Wait: on call 2: root_a ran standalone +5+7 (=535), THEN Transaction aborted (+500 rolled back).
        // Call 3: root_a starts at 535, +5+7 = 547, +500 +1 = 1048!
        // root_b started at 32 -> call 2 standalone +2 +20 = 54 -> call 3: 54 + 2 = 56, shadow_b: 56 + 20 = 76!
        assert.deepEqual(loaded.execute({ abort_txn: false }), {
            root_a_after_sub: 547n,
            root_b_isolated: 56n,
            metrics_single: 127n,
            legacy_default: 17n,
            shadow_b: 76n,
            root_a_live: 1048n
        })
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S2-multi-root-b1 runtime E2E: generated RootCells structural checks and atomic cross-root Transaction commit & rollback', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zx-s2-multiroot-b1-'))

    try {
        const multi_project = join(directory, 'multi')
        const single_project = join(directory, 'single')
        const multi_addon = join(directory, 'multi.node')
        const single_addon = join(directory, 'single.node')

        writeProjectFiles(multi_project, {
            'counter.state.zx': `import { createState } from "std:state"

export type Counter = {
    count: u64
}

export const counter = createState<Counter>({
    name: "counter",
    initialState: { count: 10 },
    reducers: {}
})
`,
            'telemetry.state.zx': `import { createState } from "std:state"

export type Telemetry = {
    hits: u64
}

export default createState<Telemetry>({
    name: "telemetry",
    initialState: { hits: 100 },
    reducers: {}
})
`,
            'legacy.state.zx': `import { createState } from "std:state"

export type Legacy = {
    ticks: u64
}

export default createState<Legacy>({
    name: "legacy",
    initialState: { ticks: 5 },
    reducers: {}
})
`,
            'roots.state.zx': `import { configureState } from "std:state"

import { counter } from "./counter.state"
import telemetry from "./telemetry.state"

export const root_a = configureState({ slices: [counter] })
export const root_b = configureState({ slices: [counter] })
export const metrics_root = configureState({ slices: [telemetry] })
`,
            'inc_counter.zx': `import { useState } from "std:state"

import { counter } from "./counter.state"

export type Input = {
    delta: u64,
    abort: bool
}

export type Output = u64

export default function (in: Input): Output {
    const [snap, set_counter] = useState(counter)

    set_counter(draft => {
        draft.count += in.delta
    })

    const guard_items: u64[] = [snap.count]

    if (in.abort) {
        return guard_items[1]
    }

    return snap.count + in.delta
}
`,
            'bump_metrics.zx': `import { useState } from "std:state"

import telemetry from "./telemetry.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [snap, set_telemetry] = useState(telemetry)

    set_telemetry(draft => {
        draft.hits += in
    })

    return snap.hits + in
}
`,
            'bump_legacy.zx': `import { useState } from "std:state"

import legacy from "./legacy.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [snap, set_legacy] = useState(legacy)

    set_legacy(draft => {
        draft.ticks += in
    })

    return snap.ticks + in
}
`,
            'run_a.rx': `<Module>
    <State from="counter" as="counter" />
    <State from="roots" as="roots" />
    <Provider state={roots.root_a} />
    <Call fn="inc_counter" in={{ delta: $in, abort: false }} />
    <Return value={$ctx.inc_counter} />
</Module>
`,
            'run_b_maybe.rx': `<Module>
    <Args
        in={{
            delta: u64,
            abort: bool
        }}
        out={u64}
    />
    <State from="counter" as="counter" />
    <State from="roots" as="roots" />
    <Provider state={roots.root_b} />
    <Call fn="inc_counter" in={{ delta: $in.delta, abort: $in.abort }} />
    <Return value={$ctx.inc_counter} />
</Module>
`,
            'main.rx': `<Module>
    <Args
        in={{
            delta_a: u64,
            delta_b: u64,
            abort_in_b: bool,
            abort_after_b: bool,
            bump_metrics_delta: u64,
            bump_legacy_delta: u64
        }}
        out={{
            a_after: u64,
            b_after: u64,
            metrics_val: u64,
            legacy_val: u64
        }}
    />
    <State from="counter" as="counter" />
    <State from="telemetry" as="telemetry" />
    <State from="legacy" as="legacy" />
    <State from="roots" as="roots" />
    <Transaction>
        <Call module="run_a.rx" in={$in.delta_a} />
        <Call module="run_b_maybe.rx" in={{ delta: $in.delta_b, abort: $in.abort_in_b }} />
        <Provider state={roots.root_a} />
        <Call fn="inc_counter" in={{ delta: 0, abort: $in.abort_after_b }} />
    </Transaction>
    <Call fn="bump_metrics" in={$in.bump_metrics_delta} />
    <Call fn="bump_legacy" in={$in.bump_legacy_delta} />
    <Return value={{
        a_after: $ctx.inc_counter,
        b_after: $ctx.run_b_maybe,
        metrics_val: $ctx.bump_metrics,
        legacy_val: $ctx.bump_legacy
    }} />
</Module>
`
        })

        writeProjectFiles(single_project, {
            'counter.state.zx': `import { createState } from "std:state"

export type Counter = {
    count: u64
}

export default createState<Counter>({
    name: "counter",
    initialState: { count: 1 },
    reducers: {}
})
`,
            'inc.zx': `import { useState } from "std:state"

import counter from "./counter.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [snap, set_counter] = useState(counter)

    set_counter(draft => {
        draft.count += in
    })

    return snap.count + in
}
`,
            'main.rx': `<Module>
    <State from="counter" as="counter" />
    <Call fn="inc" in={$in} />
    <Return value={$ctx.inc} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', multi_addon], multi_project)
        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', single_addon], single_project)

        const multi_state_dir = join(multi_project, '.zxc', 'build', 'modules', 'zxc_state')
        const multi_state_files = readdirSync(multi_state_dir).filter(name => name.endsWith('.zig'))
        assert.ok(multi_state_files.length >= 1, 'expected generated multi-root state zig file')
        const multi_state_src = readFileSync(join(multi_state_dir, multi_state_files[0]), 'utf8')

        assert.ok(multi_state_src.includes('ROOT_COUNT'), 'expected ROOT_COUNT in multi-root state.zig')
        assert.ok(multi_state_src.includes('SLOT_ROOTS'), 'expected SLOT_ROOTS in multi-root state.zig')
        assert.ok(multi_state_src.includes('RootCell = struct'), 'expected RootCell struct in multi-root state.zig')
        assert.ok(
            multi_state_src.includes('root_cells: [ROOT_COUNT]RootCell'),
            'expected root_cells array in multi-root state.zig'
        )
        assert.ok(multi_state_src.includes('fn lockTouched('), 'expected lockTouched in multi-root state.zig')
        assert.ok(multi_state_src.includes('fn unlockTouched('), 'expected unlockTouched in multi-root state.zig')
        assert.ok(
            multi_state_src.includes('fn sealPublishedRoot('),
            'expected sealPublishedRoot in multi-root state.zig'
        )
        const multi_state_without_root_cell = multi_state_src.replace(/const RootCell = struct \{[\s\S]*?\n\};/g, '')
        assert.equal(
            /^commit_lock:\s*CommitLock/m.test(multi_state_without_root_cell),
            false,
            'multi-root state.zig must not emit top-level commit_lock'
        )
        assert.equal(
            /^published_root:\s*std\.atomic\.Value/m.test(multi_state_without_root_cell),
            false,
            'multi-root state.zig must not emit top-level published_root'
        )

        const single_state_dir = join(single_project, '.zxc', 'build', 'modules', 'zxc_state')
        const single_state_files = readdirSync(single_state_dir).filter(name => name.endsWith('.zig'))
        assert.ok(single_state_files.length >= 1, 'expected generated single-root state zig file')
        const single_state_src = readFileSync(join(single_state_dir, single_state_files[0]), 'utf8')

        assert.equal(single_state_src.includes('RootCell'), false, 'single-root state.zig must not emit RootCell')
        assert.equal(single_state_src.includes('root_cells'), false, 'single-root state.zig must not emit root_cells')

        const loaded = require(multi_addon) as {
            execute: (input: {
                delta_a: bigint
                delta_b: bigint
                abort_in_b: boolean
                abort_after_b: boolean
                bump_metrics_delta: bigint
                bump_legacy_delta: bigint
            }) => {
                a_after: bigint
                b_after: bigint
                metrics_val: bigint
                legacy_val: bigint
            }
        }

        // Atomic cross-root <Transaction> commit across root_a and root_b; metrics_root and legacy untouched.
        assert.deepEqual(
            loaded.execute({
                delta_a: 7n,
                delta_b: 3n,
                abort_in_b: false,
                abort_after_b: false,
                bump_metrics_delta: 0n,
                bump_legacy_delta: 0n
            }),
            {
                a_after: 17n,
                b_after: 13n,
                metrics_val: 100n,
                legacy_val: 5n
            }
        )

        // Abort in root_b after root_a already wrote inside the same <Transaction>: both roll back.
        assert.throws(() =>
            loaded.execute({
                delta_a: 100n,
                delta_b: 200n,
                abort_in_b: true,
                abort_after_b: false,
                bump_metrics_delta: 9n,
                bump_legacy_delta: 4n
            })
        )

        // Abort back in root_a after both root_a and root_b wrote inside the same <Transaction>: both roll back.
        assert.throws(() =>
            loaded.execute({
                delta_a: 50n,
                delta_b: 60n,
                abort_in_b: false,
                abort_after_b: true,
                bump_metrics_delta: 9n,
                bump_legacy_delta: 4n
            })
        )

        // Subsequent commit sees prior committed state from call 1 only, proving full cross-root rollback.
        assert.deepEqual(
            loaded.execute({
                delta_a: 1n,
                delta_b: 2n,
                abort_in_b: false,
                abort_after_b: false,
                bump_metrics_delta: 9n,
                bump_legacy_delta: 4n
            }),
            {
                a_after: 18n,
                b_after: 15n,
                metrics_val: 109n,
                legacy_val: 9n
            }
        )
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S2-multi-root-b2 runtime E2E: disjoint-root Parallel Call and Task branches commit concurrently', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s2-multi-root-b2-'))
    const project = join(directory, 'project')
    const addon = join(directory, 'app.node')

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'counter.state.zx': `import { createState } from "std:state"

export type Counter = {
    count: u64
}

export const counter = createState<Counter>({
    name: "counter",
    initialState: { count: 10 },
    reducers: {}
})
`,
            'metrics.state.zx': `import { createState } from "std:state"

export type Metrics = {
    hits: u64
}

export default createState<Metrics>({
    name: "metrics",
    initialState: { hits: 100 },
    reducers: {}
})
`,
            'roots.state.zx': `import { configureState } from "std:state"

import { counter } from "./counter.state"
import metrics from "./metrics.state"

export const root_a = configureState({ slices: [counter] })
export const root_b = configureState({ slices: [counter] })
export const metrics_root = configureState({ slices: [metrics] })
`,
            'inc_counter.zx': `import { useState } from "std:state"

import { counter } from "./counter.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [snap, set_counter] = useState(counter)

    set_counter(draft => {
        draft.count += in
    })

    return snap.count + in
}
`,
            'read_metrics.zx': `import { useState } from "std:state"

import metrics from "./metrics.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [snap, _] = useState(metrics)

    return snap.hits + in
}
`,
            'run_a.rx': `<Module>
    <Args in={u64} out={u64} />
    <State from="counter" as="counter" />
    <State from="roots" as="roots" />
    <Provider state={roots.root_a} />
    <Call fn="inc_counter" in={$in} />
    <Return value={$ctx.inc_counter} />
</Module>
`,
            'main.rx': `<Module>
    <Args
        in={{
            da: u64,
            db: u64
        }}
        out={{
            a: u64,
            b: u64,
            m: u64
        }}
    />
    <State from="counter" as="counter" />
    <State from="metrics" as="metrics" />
    <State from="roots" as="roots" />
    <Parallel>
        <Call module="run_a.rx" in={$in.da} />
        <Task name="tb" out={$ctx.inc_counter}>
            <Provider state={roots.root_b} />
            <Call fn="inc_counter" in={$in.db} />
        </Task>
        <Task name="tm" out={$ctx.read_metrics}>
            <Provider state={roots.metrics_root} />
            <Call fn="read_metrics" in={0} />
        </Task>
    </Parallel>
    <Return
        value={{
            a: $ctx.run_a,
            b: $ctx.task.tb,
            m: $ctx.task.tm
        }}
    />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon], project)

        const loaded = require(addon) as {
            execute: (input: { da: bigint; db: bigint }) => { a: bigint; b: bigint; m: bigint }
        }

        let expected_a = 10n
        let expected_b = 10n

        for (let step = 1n; step <= 400n; step += 1n) {
            expected_a += step
            expected_b += step * 2n

            assert.deepEqual(loaded.execute({ da: step, db: step * 2n }), {
                a: expected_a,
                b: expected_b,
                m: 100n
            })
        }
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

function runWithOutput(command: string, argv: Array<string>, cwd: string) {
    return spawnSync(command, argv, { cwd, encoding: 'utf8', timeout: 180_000 })
}

test('S3b-2b CLI runtime E2E: lazy owned refs, capability io init, dynamic reverse dispose, init error, and ReadOnly Parallel Pool', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s3b2b-cli-'))
    const project = join(directory, 'project')
    const fail_project = join(directory, 'fail_project')
    const ro_project = join(directory, 'ro_project')
    const bin = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')
    const fail_bin = join(directory, process.platform === 'win32' ? 'fail.exe' : 'fail')
    const ro_bin = join(directory, process.platform === 'win32' ? 'ro.exe' : 'ro')

    const db_d_zx = `export enum Error {
    InitFailed
}

export declare ref ConnA {
    ownership: owned,
    dispose: closeA,
    sync: false
}

export declare ref ConnB {
    ownership: owned,
    dispose: closeB,
    sync: false
}

export declare ref Pool {
    ownership: owned,
    dispose: closePool,
    sync: true
}

export declare function openA(tag: string): ConnA
export declare function closeA(c: ConnA): void
export declare function useA(c: ConnA, x: u64): u64

export declare capability Db {
    connectB(io, url: string): ConnB throws { InitFailed }
}
export declare function closeB(c: ConnB): void
export declare function useB(c: ConnB, x: u64): u64

export declare function openPool(tag: string): Pool
export declare function closePool(p: Pool): void
export declare function readPool(p: Pool, x: u64): u64 concurrent
`

    const db_zig = `const std = @import("std");
const abi = @import("zxc_abi");

var a_state: u64 = 100;
var b_state: u64 = 200;
var pool_state: u64 = 300;

pub fn openA(tag: []const u8) abi.native.@"zig:db".ConnA {
    std.debug.print("INIT:a:{s}\\n", .{tag});
    return @ptrCast(&a_state);
}
pub fn closeA(_: abi.native.@"zig:db".ConnA) void {
    std.debug.print("DISPOSE:a\\n", .{});
}
pub fn useA(_: abi.native.@"zig:db".ConnA, x: u64) u64 {
    return a_state + x;
}

pub fn connectB(_: std.Io, url: []const u8) error{InitFailed}!abi.native.@"zig:db".ConnB {
    std.debug.print("INIT:b:{s}\\n", .{url});
    if (std.mem.eql(u8, url, "fail://bad")) return error.InitFailed;
    return @ptrCast(&b_state);
}
pub fn closeB(_: abi.native.@"zig:db".ConnB) void {
    std.debug.print("DISPOSE:b\\n", .{});
}
pub fn useB(_: abi.native.@"zig:db".ConnB, x: u64) u64 {
    return b_state + x;
}

pub fn openPool(tag: []const u8) abi.native.@"zig:db".Pool {
    std.debug.print("INIT:pool:{s}\\n", .{tag});
    return @ptrCast(&pool_state);
}
pub fn closePool(_: abi.native.@"zig:db".Pool) void {
    std.debug.print("DISPOSE:pool\\n", .{});
}
pub fn readPool(_: abi.native.@"zig:db".Pool, x: u64) u64 {
    return pool_state + x;
}
`

    try {
        mkdirSync(project)
        mkdirSync(fail_project)
        mkdirSync(ro_project)

        writeProjectFiles(project, {
            'pkg.yaml': `name: ref_cli
version: 0.0.0
native_interfaces:
  - specifier: zig:db
    path: db.d.zx
    module: db
native_modules:
  - name: db
    path: db.zig
`,
            'db.d.zx': db_d_zx,
            'db.zig': db_zig,
            'refs.state.zx': `import { createRef, createState } from "std:state"
import { closeA, closeB, openA } from "zig:db"

export const counter = createState({
    name: "counter",
    initialState: { count: 1 }
})

export const ref_a = createRef({
    init: () => openA("main"),
    dispose: closeA
})

export const ref_b = createRef({
    init: api => api.connectB("pg://ok"),
    dispose: closeB
})
`,
            'use_a.zx': `import { useRef, useState } from "std:state"
import { useA } from "zig:db"

import { counter, ref_a } from "./refs.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [st, set_st] = useState(counter)

    const a = useRef(ref_a)

    set_st(d => {
        d.count += 1
    })

    return useA(a.current, st.count + in)
}
`,
            'use_b.zx': `import { useRef } from "std:state"
import { useB } from "zig:db"

import { ref_b } from "./refs.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const b = useRef(ref_b)

    return useB(b.current, in)
}
`,
            'main.rx': `<Module>
    <Args in={{ order: string }} out={{ a: u64, b: u64 }} />
    <State from="refs" as="s" />
    <If on={$in.order == "ab"}>
        <Task name="a1" out={$ctx.use_a}>
            <Call fn="use_a" in={5} />
        </Task>
        <Call fn="use_b" in={6} />
        <Task name="a2" out={$ctx.use_a}>
            <Call fn="use_a" in={7} />
        </Task>
        <Return value={{ a: $ctx.task.a2, b: $ctx.use_b }} />
    </If>
    <If on={$in.order == "ba"}>
        <Call fn="use_b" in={6} />
        <Call fn="use_a" in={5} />
        <Return value={{ a: $ctx.use_a, b: $ctx.use_b }} />
    </If>
    <Call fn="use_a" in={5} />
    <Return value={{ a: $ctx.use_a, b: 0 }} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--out', bin], project)

        const ab = runWithOutput(bin, [JSON.stringify({ order: 'ab' })], project)
        assert.equal(ab.status, 0, ab.stderr)
        assert.deepEqual(JSON.parse(ab.stdout), { a: 109, b: 206 })
        assert.deepEqual(ab.stderr.trim().split('\n'), ['INIT:a:main', 'INIT:b:pg://ok', 'DISPOSE:b', 'DISPOSE:a'])

        const ba = runWithOutput(bin, [JSON.stringify({ order: 'ba' })], project)
        assert.equal(ba.status, 0, ba.stderr)
        assert.deepEqual(JSON.parse(ba.stdout), { a: 106, b: 206 })
        assert.deepEqual(ba.stderr.trim().split('\n'), ['INIT:b:pg://ok', 'INIT:a:main', 'DISPOSE:a', 'DISPOSE:b'])

        const a_only = runWithOutput(bin, [JSON.stringify({ order: 'a_only' })], project)
        assert.equal(a_only.status, 0, a_only.stderr)
        assert.deepEqual(JSON.parse(a_only.stdout), { a: 106, b: 0 })
        assert.deepEqual(a_only.stderr.trim().split('\n'), ['INIT:a:main', 'DISPOSE:a'])

        // Init error path: ref_a succeeds and is disposed; ref_b fails and is NOT disposed.
        writeProjectFiles(fail_project, {
            'pkg.yaml': `name: ref_fail
version: 0.0.0
native_interfaces:
  - specifier: zig:db
    path: db.d.zx
    module: db
native_modules:
  - name: db
    path: db.zig
`,
            'db.d.zx': db_d_zx,
            'db.zig': db_zig,
            'refs.state.zx': `import { createRef } from "std:state"
import { closeA, closeB, openA } from "zig:db"

export const ref_a = createRef({
    init: () => openA("ok"),
    dispose: closeA
})

export const ref_b = createRef({
    init: api => api.connectB("fail://bad"),
    dispose: closeB
})
`,
            'use_a.zx': `import { useRef } from "std:state"
import { useA } from "zig:db"

import { ref_a } from "./refs.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const a = useRef(ref_a)

    return useA(a.current, in)
}
`,
            'use_b.zx': `import { useRef } from "std:state"
import { useB } from "zig:db"

import { ref_b } from "./refs.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const b = useRef(ref_b)

    return useB(b.current, in)
}
`,
            'main.rx': `<Module>
    <Args in={u64} out={u64} />
    <State from="refs" as="s" />
    <Call fn="use_a" in={$in} />
    <Call fn="use_b" in={$ctx.use_a} />
    <Return value={$ctx.use_b} />
</Module>
`
        })
        runCommand(compiler, ['build', 'main.rx', '--out', fail_bin], fail_project)
        const fail_run = runWithOutput(fail_bin, ['1'], fail_project)
        assert.notEqual(fail_run.status, 0)
        assert.deepEqual(fail_run.stderr.trim().split('\n'), [
            'INIT:a:ok',
            'INIT:b:fail://bad',
            'DISPOSE:a',
            'error: InitFailed'
        ])

        // Policy.ReadOnly-only sync Pool in <Parallel>
        writeProjectFiles(ro_project, {
            'pkg.yaml': `name: ref_ro
version: 0.0.0
native_interfaces:
  - specifier: zig:db
    path: db.d.zx
    module: db
native_modules:
  - name: db
    path: db.zig
`,
            'db.d.zx': db_d_zx,
            'db.zig': db_zig,
            'pool.state.zx': `import { createRef } from "std:state"
import { closePool, openPool } from "zig:db"

export const pool = createRef({
    init: () => openPool("shared"),
    dispose: closePool
})
`,
            'read_pool.zx': `import { useRef } from "std:state"
import { readPool } from "zig:db"

import { pool } from "./pool.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const p = useRef(pool)

    return readPool(p.current, in)
}
`,
            'main.rx': `<Module>
    <Args in={u64} out={u64} />
    <State from="pool" as="p" />
    <Parallel>
        <Task name="p1" out={$ctx.read_pool}>
            <Call fn="read_pool" in={$in} />
        </Task>
        <Task name="p2" out={$ctx.read_pool}>
            <Call fn="read_pool" in={$in + 10} />
        </Task>
    </Parallel>
    <Return value={$ctx.task.p1 + $ctx.task.p2} />
</Module>
`
        })
        runCommand(compiler, ['build', 'main.rx', '--out', ro_bin], ro_project)
        const ro_run = runWithOutput(ro_bin, ['5'], ro_project)
        assert.equal(ro_run.status, 0, ro_run.stderr)
        assert.equal(Number(JSON.parse(ro_run.stdout)), 620)
        assert.deepEqual(ro_run.stderr.trim().split('\n'), ['INIT:pool:shared', 'DISPOSE:pool'])
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S3b-2b Node addon runtime E2E: owned ref initializes once and persists handle across requests', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s3b2b-node-'))
    const project = join(directory, 'project')
    const addon = join(directory, 'app.node')

    try {
        mkdirSync(project)
        writeProjectFiles(project, {
            'pkg.yaml': `name: ref_node
version: 0.0.0
native_interfaces:
  - specifier: zig:cache
    path: cache.d.zx
    module: cache
native_modules:
  - name: cache
    path: cache.zig
`,
            'cache.d.zx': `export type HandleStats = {
    id: u64,
    total: u64
}

export declare ref Handle {
    ownership: owned,
    dispose: closeHandle,
    sync: false
}

export declare function openHandle(): Handle
export declare function closeHandle(h: Handle): void
export declare function bump(h: Handle, delta: u64): HandleStats
`,
            'cache.zig': `const abi = @import("zxc_abi");

const Entry = struct { id: u64, total: u64 };
var init_count: u64 = 0;
var slot: Entry = .{ .id = 0, .total = 0 };

pub fn openHandle() abi.native.@"zig:cache".Handle {
    init_count += 1;
    slot = .{ .id = init_count, .total = 0 };
    return @ptrCast(&slot);
}

pub fn closeHandle(_: abi.native.@"zig:cache".Handle) void {}

pub fn bump(h: abi.native.@"zig:cache".Handle, delta: u64) abi.native.@"zig:cache".HandleStats {
    const ptr: *Entry = @ptrCast(@alignCast(@constCast(h)));
    ptr.total += delta;
    return .{ .id = ptr.id, .total = ptr.total };
}
`,
            'cache.state.zx': `import { createRef } from "std:state"
import { closeHandle, openHandle } from "zig:cache"

export const handle = createRef({
    init: () => openHandle(),
    dispose: closeHandle
})
`,
            'use.zx': `import { useRef } from "std:state"
import { bump } from "zig:cache"

import { handle } from "./cache.state"

export type Input = u64

export type Output = {
    id: u64,
    total: u64
}

export default function (in: Input): Output {
    const h = useRef(handle)

    return bump(h.current, in)
}
`,
            'main.rx': `<Module>
    <Args in={u64} out={{ id: u64, total: u64 }} />
    <State from="cache" as="c" />
    <Call fn="use" in={$in} />
    <Return value={$ctx.use} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon], project)

        const loaded = require(addon) as {
            execute: (input: bigint) => { id: bigint; total: bigint }
        }

        assert.deepEqual(loaded.execute(10n), { id: 1n, total: 10n })
        assert.deepEqual(loaded.execute(5n), { id: 1n, total: 15n })
        assert.deepEqual(loaded.execute(1n), { id: 1n, total: 16n })
        assert.deepEqual(loaded.execute(4n), { id: 1n, total: 20n })
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S3b-2b Zig host E2E: State.init borrowed Refs, owned lazy lifecycle, and missing-Refs compile error', () => {
    if (!zig_exe || !ref_host_gen) return

    const directory = mkdtempSync(join(tmpdir(), 'zxc-s3b2b-host-'))
    const project = join(directory, 'project')
    const gen = join(directory, 'gen')

    try {
        mkdirSync(project)
        mkdirSync(gen)

        writeProjectFiles(project, {
            'db.d.zx': `export declare ref Conn {
    ownership: owned,
    dispose: close,
    sync: false
}

export declare function open(): Conn
export declare function close(c: Conn): void
export declare function readConn(c: Conn, x: u64): u64
`,
            'ui.d.zx': `export declare ref Window {
    ownership: borrowed
}

export declare function winMagic(w: Window): u64
`,
            'db.state.zx': `import { createRef, createState } from "std:state"
import { close, open } from "zig:db"

import type { Window } from "zig:ui"

export const counter = createState({
    name: "counter",
    initialState: { count: 1 }
})

export const db = createRef({
    init: () => open(),
    dispose: close
})

export const host_win = createRef<Window>()
`,
            'use.zx': `import { useRef, useState } from "std:state"
import { readConn } from "zig:db"
import { winMagic } from "zig:ui"

import { counter, db, host_win } from "./db.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [st, set_st] = useState(counter)

    const conn = useRef(db)
    const win = useRef(host_win)
    const next = readConn(conn.current, st.count + winMagic(win.current) + in)

    set_st(d => {
        d.count = next
    })

    return next
}
`,
            'main.rx': `<Module>
    <Args in={u64} out={u64} />
    <State from="db" as="s" />
    <Call fn="use" in={$in} />
    <Return value={$ctx.use} />
</Module>
`
        })

        runCommand(ref_host_gen, [gen], project)

        writeProjectFiles(gen, {
            'db.zig': `const abi = @import("zxc_abi");
pub var open_count: u64 = 0;
pub var dispose_count: u64 = 0;
var conn_val: u64 = 100;

pub fn open() abi.native.@"zig:db".Conn {
    open_count += 1;
    return @ptrCast(&conn_val);
}
pub fn close(_: abi.native.@"zig:db".Conn) void {
    dispose_count += 1;
}
pub fn readConn(_: abi.native.@"zig:db".Conn, x: u64) u64 {
    return conn_val + x;
}
`,
            'ui.zig': `const abi = @import("zxc_abi");
pub const HostWin = struct { magic: u64 };
pub fn winMagic(w: abi.native.@"zig:ui".Window) u64 {
    const ptr: *const HostWin = @ptrCast(@alignCast(w));
    return ptr.magic;
}
`,
            'host_ok_test.zig': `const std = @import("std");
const State = @import("zxc_state");
const db = @import("db");
const ui = @import("ui");

test "borrowed Refs via State.init and lazy owned dispose" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var win = ui.HostWin{ .magic = 40 };
    db.open_count = 0;
    db.dispose_count = 0;

    var state = State.init(&arena, .{ .host_win = @ptrCast(&win) });
    {
        defer state.deinit();
        try state.initialize();
        try std.testing.expectEqual(@as(u64, 0), db.open_count);

        var r1 = state.request();
        defer r1.deinit();
        const o1 = try r1.execute(1);
        try std.testing.expectEqual(@as(u64, 142), o1);
        try std.testing.expectEqual(@as(u64, 1), db.open_count);

        var r2 = state.request();
        defer r2.deinit();
        const o2 = try r2.execute(2);
        try std.testing.expectEqual(@as(u64, 284), o2);
        try std.testing.expectEqual(@as(u64, 1), db.open_count);
        try std.testing.expectEqual(@as(u64, 0), db.dispose_count);
    }
    try std.testing.expectEqual(@as(u64, 1), db.dispose_count);
}
`,
            'host_missing_test.zig': `const std = @import("std");
const State = @import("zxc_state");

test "missing refs field must fail compilation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var state = State{ .arena = &arena };
    try state.initialize();
}
`
        })

        const manifest_lines = readFileSync(join(gen, 'manifest.tsv'), 'utf8')
            .trim()
            .split('\n')
            .filter(Boolean)
            .map(l => l.split('\t'))

        const mods: string[] = []
        const mod_deps = new Map<string, string[]>()
        for (const [owner, target] of manifest_lines) {
            if (owner === 'mod') {
                mods.push(target)
            } else {
                const list = mod_deps.get(owner) ?? []
                list.push(target)
                mod_deps.set(owner, list)
            }
        }

        const buildZigTestArgs = (root_file: string, root_deps: string[]): string[] => {
            const args = ['test', '-OReleaseSmall']
            for (const d of root_deps) args.push('--dep', d)
            args.push(`-Mroot=${root_file}`)
            for (const m of mods) {
                args.push('--dep', 'zxc_abi')
                for (const d of mod_deps.get(m) ?? []) args.push('--dep', d)
                args.push(`-M${m}=${m}.zig`)
            }
            args.push('--dep', 'zxc_abi')
            for (const d of mod_deps.get('entry') ?? []) args.push('--dep', d)
            args.push('-Mapplication=application.zig', '-Mzxc_abi=types.zig')
            args.push('--dep', 'zxc_abi', '-Mdb=db.zig')
            args.push('--dep', 'zxc_abi', '-Mui=ui.zig')
            return args
        }

        runCommand(zig_exe, buildZigTestArgs('host_ok_test.zig', ['zxc_state', 'db', 'ui']), gen)

        const missing = runWithOutput(zig_exe, buildZigTestArgs('host_missing_test.zig', ['zxc_state']), gen)
        assert.notEqual(missing.status, 0, 'omitting .refs in State literal must fail Zig compilation')
        assert.ok(missing.stderr.includes('missing struct field: refs'), missing.stderr)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S3b-2c Node addon runtime E2E: local atomic useRef<T> per-Call persistence, Transaction/throw non-rollback, and Parallel updates', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s3b2c-lref-'))
    const project = join(directory, 'project')
    const addon = join(directory, 'app.node')

    try {
        mkdirSync(project)
        writeProjectFiles(project, {
            'types.zx': `export enum Mode {
    Idle,
    Active,
    Done,
    Normal,
    Boosted
}

export type AppReq = {
    in_tx: bool,
    fail: bool,
    bump_flag: bool,
    delta: u64
}

export type AppRes = {
    c1: u64,
    c2: u64,
    flag: bool,
    mode: Mode,
    state_count: u64,
    mixed_hits: u64,
    parallel_total: u64
}

export type Counter = {
    count: u64,
    mode: Mode
}
`,
            'app.state.zx': counterStateSource(100),
            'counter.zx': `import { useRef } from "std:state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const hits = useRef<u64>(0)
    const next = hits.current + in

    hits.current = next

    return next
}
`,
            'flags.zx': `import { useRef } from "std:state"

import { Mode } from "./types"

export type Input = bool

export type Output = {
    flag: bool,
    mode: Mode
}

export default function (in: Input): Output {
    const seen = useRef<bool>(false)
    const mode = useRef<Mode>(Mode.Idle)

    if (in) {
        seen.current = true
        mode.current = Mode.Active
    } else if (mode.current == Mode.Active) {
        mode.current = Mode.Done
    }

    return {
        flag: seen.current,
        mode: mode.current
    }
}
`,
            'read_state.zx': `import { useState } from "std:state"

import { counter } from "./app.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [st, _] = useState(counter)

    return st.count + in
}
`,
            'mixed.zx': `import { useRef, useState } from "std:state"

import { counter } from "./app.state"

export type Input = {
    delta: u64,
    fail: bool
}

export type Output = u64

export default function (in: Input): Output {
    const [st, set_st] = useState(counter)

    const atomic_hits = useRef<u64>(0)

    atomic_hits.current = atomic_hits.current + in.delta

    set_st(draft => {
        draft.count += in.delta
    })

    const items: u64[] = [atomic_hits.current]

    if (in.fail) {
        return items[1]
    }

    return atomic_hits.current
}
`,
            'par_worker.zx': `import { useRef } from "std:state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const acc = useRef<u64>(5)

    acc.current = acc.current + in

    return acc.current
}
`,
            'site_b.rx': `<Module>
    <Call fn="counter" in={$in} />
    <Return value={$ctx.counter} />
</Module>
`,
            'tx.rx': `<Module>
    <Args in={{ delta: u64, fail: bool }} out={u64} />
    <State from="app.state" as="app" />

    <Transaction>
        <Call fn="mixed" in={$in} />
    </Transaction>
    <Return value={$ctx.mixed} />
</Module>
`,
            'main.rx': `<Module>
    <Type from="types" as="Types" />
    <Args in={Types.AppReq} out={Types.AppRes} />
    <State from="app.state" as="app" />

    <Call fn="counter" in={$in.delta} />
    <Call module="site_b.rx" in={$in.delta * 2} />
    <Call fn="flags" in={$in.bump_flag} />

    <Parallel>
        <Task name="p1">
            <Call fn="par_worker" in={$in.delta} />
            <Return value={$ctx.par_worker} />
        </Task>
        <Task name="p2">
            <Call fn="par_worker" in={$in.delta + 1} />
            <Return value={$ctx.par_worker} />
        </Task>
    </Parallel>

    <If on={$in.in_tx}>
        <Call
            module="tx.rx"
            in={{ delta: $in.delta, fail: $in.fail }}
        />
        <Call fn="read_state" in={0} />
        <Return
            value={{
                c1: $ctx.counter,
                c2: $ctx.site_b,
                flag: $ctx.flags.flag,
                mode: $ctx.flags.mode,
                state_count: $ctx.read_state,
                mixed_hits: $ctx.tx,
                parallel_total: $ctx.task.p1 + $ctx.task.p2
            }}
        />
        <Else>
            <Call
                fn="mixed"
                in={{ delta: $in.delta, fail: $in.fail }}
            />
            <Call fn="read_state" in={0} />
            <Return
                value={{
                    c1: $ctx.counter,
                    c2: $ctx.site_b,
                    flag: $ctx.flags.flag,
                    mode: $ctx.flags.mode,
                    state_count: $ctx.read_state,
                    mixed_hits: $ctx.mixed,
                    parallel_total: $ctx.task.p1 + $ctx.task.p2
                }}
            />
        </Else>
    </If>
</Module>
`
        })

        // Verify zero-State RX app with local useRef<u64>(0) compiles and runs standalone
        const zero_dir = join(directory, 'zero_state')
        const zero_addon = join(directory, 'zero.node')
        mkdirSync(zero_dir)
        writeProjectFiles(zero_dir, {
            'counter.zx': `import { useRef } from "std:state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const hits = useRef<u64>(10)

    hits.current = hits.current + in

    return hits.current
}
`,
            'site_b.rx': `<Module>
    <Call fn="counter" in={$in} />
    <Return value={$ctx.counter} />
</Module>
`,
            'main.rx': `<Module>
    <Args in={u64} out={{ a: u64, b: u64 }} />
    <Call fn="counter" in={$in} />
    <Call module="site_b.rx" in={$in + 100} />
    <Return value={{ a: $ctx.counter, b: $ctx.site_b }} />
</Module>
`
        })
        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', zero_addon], zero_dir)
        const zero_loaded = require(zero_addon) as {
            execute: (input: bigint) => { a: bigint; b: bigint }
        }
        assert.deepEqual(zero_loaded.execute(1n), { a: 11n, b: 111n })
        assert.deepEqual(zero_loaded.execute(2n), { a: 13n, b: 213n })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon], project)

        const loaded = require(addon) as {
            execute: (input: { in_tx: boolean; fail: boolean; bump_flag: boolean; delta: bigint }) => {
                c1: bigint
                c2: bigint
                flag: boolean
                mode: string
                state_count: bigint
                mixed_hits: bigint
                parallel_total: bigint
            }
        }

        // 1. Standalone commit: flag=true, mode=Active(1), State 100+3=103, mixed_hits=3
        const r1 = loaded.execute({ in_tx: false, fail: false, bump_flag: true, delta: 3n })
        assert.equal(r1.c1, 3n)
        assert.equal(r1.c2, 6n)
        assert.equal(r1.flag, true)
        assert.equal(r1.mode, 'Active')
        assert.equal(r1.state_count, 103n)
        assert.equal(r1.mixed_hits, 3n)
        assert.equal(r1.parallel_total, 5n + 3n + (5n + 4n))

        // 2. Standalone throw: atomic_hits in mixed advances +4 -> 7 before throw; State rolls back to 103;
        //    mode in flags transitions Active(1) -> Done(2)
        assert.throws(() => loaded.execute({ in_tx: false, fail: true, bump_flag: false, delta: 4n }))

        // 3. Observe standalone non-rollback & State rollback
        const r3 = loaded.execute({ in_tx: false, fail: false, bump_flag: false, delta: 1n })
        assert.equal(r3.c1, 8n)
        assert.equal(r3.c2, 16n)
        assert.equal(r3.flag, true)
        assert.equal(r3.mode, 'Done')
        assert.equal(r3.state_count, 104n)
        assert.equal(r3.mixed_hits, 8n)

        // 4. Aborted Transaction: atomic_hits on tx site advances +5 before throw; State stays 104n
        assert.throws(() => loaded.execute({ in_tx: true, fail: true, bump_flag: false, delta: 5n }))

        // 5. Observe aborted Transaction non-rollback & State rollback
        const r5 = loaded.execute({ in_tx: true, fail: false, bump_flag: false, delta: 2n })
        assert.equal(r5.c1, 15n)
        assert.equal(r5.c2, 30n)
        assert.equal(r5.state_count, 106n)
        assert.equal(r5.mixed_hits, 7n)
        assert.equal(r5.parallel_total, 5n + 3n + 4n + 1n + 5n + 2n + (5n + 4n + 5n + 2n + 6n + 3n))
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S2-rev Wave 1 E2E: direct Effect Modules, ordinary helper in if/loop, partial fs + clock Provider, and createRef direct init', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s2rev-w1-e2e-'))
    const project = join(directory, 'project')
    const execution = join(directory, 'run')
    const application = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')

    try {
        mkdirSync(project)
        mkdirSync(execution)

        writeProjectFiles(project, {
            'pkg.yaml': `name: s2rev_e2e
version: 0.0.0
native_interfaces:
  - specifier: zig:db
    path: db.d.zx
    module: db
native_modules:
  - name: db
    path: db.zig
`,
            'db.d.zx': `export declare ref Conn {
    ownership: owned,
    dispose: close,
    sync: false
}

export declare capability Db {
    connect(url: string): Conn
}

export declare function close(c: Conn): void
export declare function tagOf(c: Conn, n: u64): u64
`,
            'db.zig': `const abi = @import("zxc_abi");

var slot: u64 = 700;

pub fn connect(_: []const u8) abi.native.@"zig:db".Conn {
    return @ptrCast(&slot);
}

pub fn close(_: abi.native.@"zig:db".Conn) void {}

pub fn tagOf(_: abi.native.@"zig:db".Conn, n: u64) u64 {
    return slot + n;
}
`,
            'db.state.zx': `import { createRef, createState } from "std:state"
import dbApi from "zig:db"
import { close } from "zig:db"

export const db = createRef({
    init: () => dbApi.connect("pg://local"),
    dispose: close
})

export const counter = createState({
    name: "counter",
    initialState: { hits: 1 }
})
`,
            'mock_mono.zx': `export type Input = void

export type Output = u64

export default function (in: Input): Output {
    return 42
}
`,
            'mock_unix.zx': `export type Input = void

export type Output = i64

export default function (in: Input): Output {
    return 100
}
`,
            'mock_sleep.zx': `export type Input = u64

export type Output = void

export default function (in: Input): Output {}
`,
            'mock_clock.zx': `export { default as monotonicNs } from "./mock_mono"
export { default as sleepMs } from "./mock_sleep"
export { default as nowUnixNs } from "./mock_unix"
`,
            'mock_read_text.zx': `export type Input = { path: string, max_bytes: u64 }

export type Output = string

export default function (in: Input): Output {
    return "mock-read-text"
}
`,
            'mock_write_text.zx': `export type Input = { path: string, text: string }

export type Output = void

export default function (in: Input): Output {}
`,
            'mock_fs.zx': `export { default as readText } from "./mock_read_text"
export { default as writeText } from "./mock_write_text"
`,
            'helper.zx': `import { blake3FinalHex, blake3Init, blake3UpdateFile } from "std:crypto/blake3"
import fs from "std:fs"
import log from "std:log"
import { useRef, useState } from "std:state"
import clock from "std:time"
import { tagOf } from "zig:db"

import { counter, db } from "./db.state"

export type Input = {
    use_mock: bool,
    path: string
}

export type Output = {
    mono: u64,
    text: string,
    hash_len: u64,
    ref_tag: u64
}

export default function (in: Input): Output {
    const [st, set_st] = useState(counter)

    const conn = useRef(db)

    if (!in.use_mock) {
        fs.writeText({ path: in.path, text: "real-fs" })
    }

    const mono = loop({ pos: 0, sum: 0 }, {
        while: s => s.pos < 2,
        next: s => {
            s.sum += clock.monotonicNs()
            s.pos += 1
        },
        return: s => s.sum
    })

    log.info("s2rev-e2e")

    const text = fs.readText({ path: in.path, max_bytes: 64 })
    const b0 = blake3Init([])

    const b1 = match in.use_mock {
        true => b0,
        _ => blake3UpdateFile({ state: b0, path: in.path, size: text.bytes.length })
    }

    const hex = blake3FinalHex(b1)
    const ref_tag = tagOf(conn.current, st.hits)

    set_st(d => { d.hits += 1 })

    return {
        mono,
        text,
        hash_len: hex.length,
        ref_tag
    }
}
`,
            'main.rx': `<Module>
    <Args in={{ use_mock: bool, path: string }} out={{ mono: u64, text: string, hash_len: u64, ref_tag: u64 }} />
    <State from="db" as="d" />
    <If on={$in.use_mock}>
        <Provider capability="clock" with="mock_clock" />
        <Provider capability="fs" with="mock_fs" />
        <Call fn="helper" in={$in} />
        <Return value={$ctx.helper} />
        <Else>
            <Call fn="helper" in={$in} />
            <Return value={$ctx.helper} />
        </Else>
    </If>
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--out', application], project)

        const real_path = join(execution, 'probe.txt')
        const mocked = JSON.parse(
            runCommand(application, [JSON.stringify({ use_mock: true, path: real_path })], execution)
        )
        assert.deepEqual(mocked, {
            mono: 84,
            text: 'mock-read-text',
            hash_len: 64,
            ref_tag: 701
        })

        const real = JSON.parse(
            runCommand(application, [JSON.stringify({ use_mock: false, path: real_path })], execution)
        )
        assert.ok(real.mono > 0)
        assert.equal(real.text, 'real-fs')
        assert.equal(real.hash_len, 64)
        assert.equal(real.ref_tag, 701)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S4a single-root runtime E2E: per-slice SliceArena codegen and 1,000,000 updates RSS plateau', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zx-s4a-single-1m-'))

    try {
        const project = join(directory, 'project')
        const addon = join(directory, 's4a_single.node')

        writeProjectFiles(project, {
            'states.state.zx': `import { createState } from "std:state"

export type Cold = {
    data: u64[],
    tag: u32
}

export type Hot = {
    buf: u64[],
    count: u32
}

export const cold = createState<Cold>({
    name: "cold",
    initialState: { data: [], tag: 0 }
})

export const hot = createState<Hot>({
    name: "hot",
    initialState: { buf: [], count: 0 }
})
`,
            'update.zx': `import { useState } from "std:state"

import { cold, hot } from "./states.state"

export type Input = u32

export type Output = u32

export default function (in: Input): Output {
    const [cold_snap, set_cold] = useState(cold)
    const [hot_snap, set_hot] = useState(hot)

    if (in == 0) {
        const empty: u64[] = []

        const built = loop({ pos: 0, arr: empty }, {
            while: s => s.pos < 8192,
            next: s => {
                s.arr = s.arr.push(s.pos).value
                s.pos += 1
            },
            return: s => s.arr
        })

        set_cold(d => {
            d.data = built
            d.tag = 42
        })

        return 42
    }

    if (in == 999999999) {
        const cold_ok =
            cold_snap.data.length == 8192 && cold_snap.data[0] == 0 &&
                cold_snap.data[8191] == 8191

        if (cold_ok) {
            return cold_snap.tag
        }

        return 0
    }

    const s: u64 = in

    set_hot(d => {
        d.buf = [
            s,
            s + 1,
            s + 2,
            s + 3,
            s + 4,
            s + 5,
            s + 6,
            s + 7
        ]
        d.count += 1
    })

    return hot_snap.count + 1
}
`,
            'main.rx': `<Module>
    <Args in={u32} out={u32} />
    <State from="states" as="s" />
    <Call fn="update" in={$in} />
    <Return value={$ctx.update} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--optimize', 'fast', '--out', addon], project)

        const state_dir = join(project, '.zxc', 'build', 'modules', 'zxc_state')
        const state_files = readdirSync(state_dir).filter(name => name.endsWith('.zig'))
        assert.ok(state_files.length >= 1, 'expected generated single-root state zig file')
        const state_src = readFileSync(join(state_dir, state_files[0]), 'utf8')

        for (const sym of [
            'SliceArena',
            'slice_arenas',
            'buildSliceSrc',
            'evacuateSlice',
            'tryEvacuateSlice',
            'promoteDirtySlices'
        ]) {
            assert.ok(state_src.includes(sym), `expected ${sym} in generated zxc_state`)
        }

        const loaded = require(addon) as { execute: (step: number) => number }
        assert.equal(loaded.execute(0), 42)

        let last = 0
        let rss_100k = 0
        let rss_500k = 0
        let rss_1m = 0

        for (let i = 1; i <= 1_000_000; i += 1) {
            last = loaded.execute(i)
            if (i === 100_000) {
                rss_100k = process.memoryUsage().rss
            } else if (i === 500_000) {
                rss_500k = process.memoryUsage().rss
            } else if (i === 1_000_000) {
                rss_1m = process.memoryUsage().rss
            }
        }

        console.log(`[S4a Node 1M E2E] rss_100k=${rss_100k} rss_500k=${rss_500k} rss_1m=${rss_1m}`)

        assert.equal(last, 1_000_000)
        assert.equal(loaded.execute(999_999_999), 42)
        assert.ok(
            rss_1m <= rss_100k * 1.5 + 32 * 1024 * 1024,
            `expected flat RSS plateau: 100k=${rss_100k} 1m=${rss_1m}`
        )
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S4a multi-root runtime E2E: per-slice SliceArena codegen, cold/hot isolation, and cross-root Transaction', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zx-s4a-multiroot-'))

    try {
        const project = join(directory, 'project')
        const addon = join(directory, 's4a_multi.node')

        writeProjectFiles(project, {
            'states.state.zx': `import { createState } from "std:state"

export type Cold = {
    data: u64[],
    tag: u64
}

export type Hot = {
    buf: u64[],
    count: u64
}

export const cold = createState<Cold>({
    name: "cold",
    initialState: { data: [], tag: 0 }
})

export const hot = createState<Hot>({
    name: "hot",
    initialState: { buf: [], count: 0 }
})
`,
            'other.state.zx': `import { createState } from "std:state"

export type Other = {
    tags: u64[],
    total: u64
}

export const other = createState<Other>({
    name: "other",
    initialState: { tags: [], total: 0 }
})
`,
            'roots.state.zx': `import { configureState } from "std:state"

import { cold, hot } from "./states.state"
import { other } from "./other.state"

export const root_a = configureState({ slices: [cold, hot] })
export const root_b = configureState({ slices: [other] })
`,
            'update_a.zx': `import { useState } from "std:state"

import { cold, hot } from "./states.state"

export type Input = {
    op: u64,
    step: u64
}

export type Output = u64

export default function (in: Input): Output {
    const [cold_snap, set_cold] = useState(cold)
    const [hot_snap, set_hot] = useState(hot)

    if (in.op == 0) {
        const empty: u64[] = []

        const built = loop({ pos: 0, arr: empty }, {
            while: s => s.pos < 8192,
            next: s => {
                s.arr = s.arr.push(s.pos).value
                s.pos += 1
            },
            return: s => s.arr
        })

        set_cold(d => {
            d.data = built
            d.tag = 42
        })

        return 42
    }

    if (in.op == 99) {
        const cold_ok =
            cold_snap.data.length == 8192 && cold_snap.data[0] == 0 &&
                cold_snap.data[8191] == 8191

        if (cold_ok) {
            return cold_snap.tag
        }

        return 0
    }

    set_hot(d => {
        d.buf = [
            in.step,
            in.step + 1,
            in.step + 2,
            in.step + 3,
            in.step + 4,
            in.step + 5,
            in.step + 6,
            in.step + 7
        ]
        d.count += 1
    })

    const guard_items: u64[] = [hot_snap.count]

    if (in.op == 88) {
        return guard_items[1]
    }

    return hot_snap.count + 1
}
`,
            'update_b.zx': `import { useState } from "std:state"

import { other } from "./other.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [snap, set_other] = useState(other)

    set_other(d => {
        d.tags = [in, in + 1, in + 2, in + 3]
        d.total += in
    })

    return snap.total + in
}
`,
            'run_a.rx': `<Module>
    <Args in={{ op: u64, step: u64 }} out={u64} />
    <State from="states" as="s" />
    <State from="roots" as="roots" />
    <Provider state={roots.root_a} />
    <Call fn="update_a" in={$in} />
    <Return value={$ctx.update_a} />
</Module>
`,
            'run_b.rx': `<Module>
    <Args in={u64} out={u64} />
    <State from="other" as="o" />
    <State from="roots" as="roots" />
    <Provider state={roots.root_b} />
    <Call fn="update_b" in={$in} />
    <Return value={$ctx.update_b} />
</Module>
`,
            'main.rx': `<Module>
    <Args in={{ mode: u64, step: u64 }} out={u64} />
    <State from="states" as="s" />
    <State from="other" as="o" />
    <State from="roots" as="roots" />
    <If on={$in.mode == 0}>
        <Call module="run_a.rx" in={{ op: 0, step: $in.step }} />
        <Return value={$ctx.run_a} />
        <Else>
            <If on={$in.mode == 1}>
                <Call module="run_a.rx" in={{ op: 1, step: $in.step }} />
                <Return value={$ctx.run_a} />
                <Else>
                    <If on={$in.mode == 2}>
                        <Transaction>
                            <Call module="run_a.rx" in={{ op: 1, step: $in.step }} />
                            <Call module="run_b.rx" in={$in.step} />
                        </Transaction>
                        <Return value={$ctx.run_a + $ctx.run_b} />
                        <Else>
                            <If on={$in.mode == 3}>
                                <Transaction>
                                    <Call module="run_b.rx" in={$in.step} />
                                    <Call module="run_a.rx" in={{ op: 88, step: $in.step }} />
                                </Transaction>
                                <Return value={$ctx.run_a} />
                                <Else>
                                    <Call module="run_a.rx" in={{ op: 99, step: 0 }} />
                                    <Return value={$ctx.run_a} />
                                </Else>
                            </If>
                        </Else>
                    </If>
                </Else>
            </If>
        </Else>
    </If>
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--optimize', 'fast', '--out', addon], project)

        const state_dir = join(project, '.zxc', 'build', 'modules', 'zxc_state')
        const state_files = readdirSync(state_dir).filter(name => name.endsWith('.zig'))
        assert.ok(state_files.length >= 1, 'expected generated multi-root state zig file')
        const state_src = readFileSync(join(state_dir, state_files[0]), 'utf8')

        for (const sym of [
            'SliceArena',
            'slice_arenas',
            'buildSliceSrcMulti',
            'evacuateSliceRoot',
            'tryEvacuateSliceRoot',
            'promoteDirtySlicesMulti'
        ]) {
            assert.ok(state_src.includes(sym), `expected ${sym} in generated multi-root zxc_state`)
        }

        const loaded = require(addon) as { execute: (input: { mode: bigint; step: bigint }) => bigint }

        assert.equal(loaded.execute({ mode: 0n, step: 0n }), 42n)

        for (let i = 1n; i <= 2000n; i += 1n) {
            assert.equal(loaded.execute({ mode: 1n, step: i }), i)
        }

        assert.equal(loaded.execute({ mode: 2n, step: 50n }), 2001n + 50n)

        assert.throws(() => loaded.execute({ mode: 3n, step: 999n }))

        assert.equal(loaded.execute({ mode: 2n, step: 10n }), 2002n + 60n)
        assert.equal(loaded.execute({ mode: 4n, step: 0n }), 42n)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S4b-1 runtime E2E: positional local state isolation, Transaction rollback, and 10k-key bounded LRU eviction', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s4b1-runtime-'))
    const project = join(directory, 'project')
    const addon = join(directory, 'local_state_app.node')

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'counter.zx': `import { useState } from "std:state"

export type Input = {
    delta: u64,
    fail: bool
}

export type Output = u64

export default function (in: Input): Output {
    const [count, set_count] = useState(0)

    set_count(count + in.delta)

    if (in.fail) {
        const items: u64[] = [count]

        return items[1]
    }

    return count
}
`,
            'lru_cache.zx': `import { useState } from "std:state"

export type Input = {
    key: string,
    write: bool,
    val: u64
}

export type Output = u64

export default function (in: Input): Output {
    const [cached, set_cached] = useState(0, { key: in.key, capacity: 64 })

    if (in.write) {
        set_cached(in.val)
    }

    return cached
}
`,
            'sub_a.rx': `<Module>
    <Args in={{ delta: u64, fail: bool }} out={u64} />
    <Call fn="counter" in={$in} />
    <Return value={$ctx.counter} />
</Module>
`,
            'sub_b.rx': `<Module>
    <Args in={{ delta: u64, fail: bool }} out={u64} />
    <Call fn="counter" in={$in} />
    <Return value={$ctx.counter} />
</Module>
`,
            'main.rx': `<Module>
    <Args in={{ mode: u64, key: string, val: u64, fail: bool }} out={{ a: u64, b: u64, lru: u64 }} />
    <If on={$in.mode == 0}>
        <Transaction>
            <Call module="sub_a.rx" in={{ delta: $in.val, fail: false }} />
            <Call module="sub_b.rx" in={{ delta: $in.val * 10, fail: $in.fail }} />
        </Transaction>
        <Return value={{ a: $ctx.sub_a, b: $ctx.sub_b, lru: 0 }} />
        <Else>
            <Call fn="lru_cache" in={{ key: $in.key, write: $in.mode == 1, val: $in.val }} />
            <Return value={{ a: 0, b: 0, lru: $ctx.lru_cache }} />
        </Else>
    </If>
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--optimize', 'fast', '--out', addon], project)

        const loaded = require(addon) as {
            execute: (input: { mode: bigint; key: string; val: bigint; fail: boolean }) => {
                a: bigint
                b: bigint
                lru: bigint
            }
        }

        // Positional isolation + Transaction commit/rollback on local states without <State>
        const first = loaded.execute({ mode: 0n, key: '', val: 3n, fail: false })
        assert.deepEqual(first, { a: 0n, b: 0n, lru: 0n })

        assert.throws(() => loaded.execute({ mode: 0n, key: '', val: 99n, fail: true }))

        // Previous committed values (3 and 30) remain intact after Transaction rollback!
        const after_rb = loaded.execute({ mode: 0n, key: '', val: 2n, fail: false })
        assert.deepEqual(after_rb, { a: 3n, b: 30n, lru: 0n })

        const final_cnt = loaded.execute({ mode: 0n, key: '', val: 0n, fail: false })
        assert.deepEqual(final_cnt, { a: 5n, b: 50n, lru: 0n })

        // Bounded 10,000-key LRU test with capacity = 64
        for (let i = 0; i < 10_000; i += 1) {
            const res = loaded.execute({ mode: 1n, key: `k_${i}`, val: BigInt(i + 1), fail: false })
            assert.equal(res.lru, 0n)
        }

        // Last 64 keys (k_9936 .. k_9999) are still cached
        for (let i = 9936; i < 10_000; i += 1) {
            const res = loaded.execute({ mode: 2n, key: `k_${i}`, val: 0n, fail: false })
            assert.equal(res.lru, BigInt(i + 1))
        }

        // Earlier keys (k_0 .. k_9935) were evicted -> return default 0
        for (const evicted of [0, 100, 5000, 9935]) {
            const res = loaded.execute({ mode: 2n, key: `k_${evicted}`, val: 0n, fail: false })
            assert.equal(res.lru, 0n)
        }
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S4b-2 runtime E2E: useMemo auto-deps, keyed bounded LRU memoization, positional isolation, and Transaction rollback', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s4b2-memo-e2e-'))
    const project = join(directory, 'project')
    const addon = join(directory, 'app.node')
    try {
        mkdirSync(project)
        writeProjectFiles(project, {
            'memo_worker.zx': `import { useMemo } from "std:state"

export type Input = {
    x: u64,
    key: string,
    payload: u64,
    fail: bool
}

export type Output = {
    auto: u64,
    keyed: u64
}

export default function (in: Input): Output {
    const auto = useMemo(() => in.x * 100 + 7)
    const keyed = useMemo(() => in.payload * 10 + 1, { key: in.key, capacity: 2 })

    if (in.fail) {
        const items: u64[] = [auto]

        return {
            auto: items[1],
            keyed
        }
    }

    return {
        auto,
        keyed
    }
}
`,
            'sub_a.rx': `<Module>
    <Args in={{ x: u64, key: string, payload: u64, fail: bool }} out={{ auto: u64, keyed: u64 }} />
    <Call fn="memo_worker" in={$in} />
    <Return value={$ctx.memo_worker} />
</Module>
`,
            'sub_b.rx': `<Module>
    <Args in={{ x: u64, key: string, payload: u64, fail: bool }} out={{ auto: u64, keyed: u64 }} />
    <Call fn="memo_worker" in={$in} />
    <Return value={$ctx.memo_worker} />
</Module>
`,
            'main.rx': `<Module>
    <Args in={{ x_a: u64, x_b: u64, key: string, payload_a: u64, payload_b: u64, fail: bool }} out={{ a_auto: u64, a_keyed: u64, b_auto: u64, b_keyed: u64 }} />
    <Transaction>
        <Call module="sub_a.rx" in={{ x: $in.x_a, key: $in.key, payload: $in.payload_a, fail: false }} />
        <Call module="sub_b.rx" in={{ x: $in.x_b, key: $in.key, payload: $in.payload_b, fail: $in.fail }} />
    </Transaction>
    <Return value={{ a_auto: $ctx.sub_a.auto, a_keyed: $ctx.sub_a.keyed, b_auto: $ctx.sub_b.auto, b_keyed: $ctx.sub_b.keyed }} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--optimize', 'fast', '--out', addon], project)

        const loaded = require(addon) as {
            execute: (input: {
                x_a: bigint
                x_b: bigint
                key: string
                payload_a: bigint
                payload_b: bigint
                fail: boolean
            }) => {
                a_auto: bigint
                a_keyed: bigint
                b_auto: bigint
                b_keyed: bigint
            }
        }

        // First call caches both sub_a and sub_b independently under positional hooks
        assert.deepEqual(
            loaded.execute({ x_a: 2n, x_b: 5n, key: 'alpha', payload_a: 3n, payload_b: 8n, fail: false }),
            { a_auto: 207n, a_keyed: 31n, b_auto: 507n, b_keyed: 81n }
        )

        // Same key skips factory even when payload changes
        assert.deepEqual(
            loaded.execute({ x_a: 2n, x_b: 5n, key: 'alpha', payload_a: 999n, payload_b: 999n, fail: false }),
            { a_auto: 207n, a_keyed: 31n, b_auto: 507n, b_keyed: 81n }
        )

        // Transaction rollback when cache miss in sub_a precedes throw in sub_b
        assert.throws(() =>
            loaded.execute({ x_a: 9n, x_b: 5n, key: 'k_fail', payload_a: 44n, payload_b: 1n, fail: true })
        )

        // After rollback, k_fail was NOT cached (recomputes with new payload_a=7), while alpha stayed intact
        assert.deepEqual(
            loaded.execute({ x_a: 9n, x_b: 5n, key: 'k_fail', payload_a: 7n, payload_b: 9n, fail: false }),
            { a_auto: 907n, a_keyed: 71n, b_auto: 507n, b_keyed: 91n }
        )

        // Touch alpha -> inserts beta -> evicts k_fail (capacity=2)
        assert.deepEqual(
            loaded.execute({ x_a: 9n, x_b: 5n, key: 'alpha', payload_a: 111n, payload_b: 222n, fail: false }),
            { a_auto: 907n, a_keyed: 31n, b_auto: 507n, b_keyed: 81n }
        )
        assert.deepEqual(loaded.execute({ x_a: 9n, x_b: 5n, key: 'beta', payload_a: 4n, payload_b: 5n, fail: false }), {
            a_auto: 907n,
            a_keyed: 41n,
            b_auto: 507n,
            b_keyed: 51n
        })
        assert.deepEqual(
            loaded.execute({ x_a: 9n, x_b: 5n, key: 'alpha', payload_a: 0n, payload_b: 0n, fail: false }),
            { a_auto: 907n, a_keyed: 31n, b_auto: 507n, b_keyed: 81n }
        )
        assert.deepEqual(
            loaded.execute({ x_a: 9n, x_b: 5n, key: 'k_fail', payload_a: 12n, payload_b: 13n, fail: false }),
            { a_auto: 907n, a_keyed: 121n, b_auto: 507n, b_keyed: 131n }
        )
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S5a runtime E2E: HTTP Gateway multithreaded State read/write & disjoint-slice Parallel benchmark', async () => {
    const { createConnection, createServer } = await import('node:net')
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s5a-gateway-'))
    const project = join(directory, 'project')
    const binary = join(directory, process.platform === 'win32' ? 's5a_gw.exe' : 's5a_gw')

    const reservation = createServer()
    await new Promise<void>((resolveReady, rejectReady) => {
        reservation.once('error', rejectReady)
        reservation.listen(0, '127.0.0.1', resolveReady)
    })
    const addr = reservation.address()
    assert.ok(addr && typeof addr !== 'string')
    const port = addr.port
    await new Promise<void>((resolveClose, rejectClose) =>
        reservation.close(err => (err ? rejectClose(err) : resolveClose()))
    )

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'counter.state.zx': `import { createSelector, createState } from "std:state"

export type Counter = {
    count: u64
}

export const counter = createState<Counter>({
    name: "counter",
    initialState: { count: 0 },
    reducers: {
        added: (state, delta: u64) => {
            state.count += delta
        }
    }
})

export const select_count = createSelector(counter, s => s.count)
`,
            'metrics.state.zx': `import { createSelector, createState } from "std:state"

export type Metrics = {
    ops: u64
}

export const metrics = createState<Metrics>({
    name: "metrics",
    initialState: { ops: 0 },
    reducers: {
        bumped: (state, delta: u64) => {
            state.ops += delta
        }
    }
})

export const select_ops = createSelector(metrics, s => s.ops)
`,
            'get_count.zx': `import { useSelector } from "std:state"

import { select_count } from "./counter.state"
import { select_ops } from "./metrics.state"

export type Input = void

export type Output = {
    count: u64,
    ops: u64
}

export default function (in: Input): Output {
    const count = useSelector(select_count)
    const ops = useSelector(select_ops)

    return {
        count,
        ops
    }
}
`,
            'inc.zx': `import { useDispatch, useSelector } from "std:state"

import { counter, select_count } from "./counter.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const before = useSelector(select_count)

    const { added } = useDispatch(counter)

    added(in)

    return before
}
`,
            'bump_metrics.zx': `import { useDispatch, useSelector } from "std:state"

import { metrics, select_ops } from "./metrics.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const before = useSelector(select_ops)

    const { bumped } = useDispatch(metrics)

    bumped(in)

    return before
}
`,
            'get_count.rx': `<Module>
    <Args in={void} out={{ count: u64, ops: u64 }} />
    <State from="counter" as="counter" />
    <State from="metrics" as="metrics" />
    <Call fn="get_count" in={$in} />
    <Return value={$ctx.get_count} />
</Module>
`,
            'inc_one.rx': `<Module>
    <Args in={u64} out={u64} />
    <State from="counter" as="counter" />
    <Call fn="inc" in={$in} />
    <Return value={$ctx.inc} />
</Module>
`,
            'par_both.rx': `<Module>
    <Args in={u64} out={{ count: u64, ops: u64 }} />
    <State from="counter" as="counter" />
    <State from="metrics" as="metrics" />
    <Parallel>
        <Call fn="inc" in={$in} />
        <Call fn="bump_metrics" in={$in} />
    </Parallel>
    <Return value={{ count: $ctx.inc, ops: $ctx.bump_metrics }} />
</Module>
`,
            'main.gateway.rx': `<Gateway name="s5a_gw" listen="127.0.0.1:${port}" max_header_bytes={4096} max_body_bytes={4096}>
    <Route method="GET" path="/count" service="get_count" />
    <Route method="POST" path="/inc" service="inc_one" />
    <Route method="POST" path="/parallel" service="par_both" />
</Gateway>
`
        })

        runCommand(compiler, ['build', 'main.gateway.rx', '--optimize', 'fast', '--out', binary], project)

        const child = spawn(binary, [], { cwd: project, stdio: ['ignore', 'pipe', 'pipe'] })
        const errors: Array<Buffer> = []
        let exited = false
        const closed = new Promise<void>((resExit, rejExit) => {
            child.on('error', rejExit)
            child.on('close', () => {
                exited = true
                resExit()
            })
        })
        child.stderr.on('data', (chunk: Buffer) => errors.push(chunk))

        try {
            const deadline = Date.now() + 15_000
            while (true) {
                assert.equal(exited, false, Buffer.concat(errors).toString())
                const ready = await new Promise<boolean>((resReady, rejReady) => {
                    const sock = createConnection({ host: '127.0.0.1', port })
                    sock.on('connect', () => {
                        sock.end()
                        resReady(true)
                    })
                    sock.on('error', (err: NodeJS.ErrnoException) =>
                        err.code === 'ECONNREFUSED' ? resReady(false) : rejReady(err)
                    )
                })
                if (ready) break
                assert.ok(Date.now() < deadline, 'S5a HTTP Gateway startup timed out')
                await setTimeout(25)
            }

            const base = `http://127.0.0.1:${port}`
            const started = performance.now()

            const writerTasks = Array.from({ length: 8 }, () =>
                (async () => {
                    for (let i = 0; i < 40; i += 1) {
                        const r1 = await fetch(`${base}/inc`, { method: 'POST', body: '1' })
                        assert.equal(r1.status, 200)
                        await r1.text()
                        const r2 = await fetch(`${base}/parallel`, { method: 'POST', body: '1' })
                        assert.equal(r2.status, 200)
                        await r2.text()
                    }
                })()
            )
            const readerTasks = Array.from({ length: 8 }, () =>
                (async () => {
                    for (let i = 0; i < 40; i += 1) {
                        const r = await fetch(`${base}/count`)
                        assert.equal(r.status, 200)
                        const body = (await r.json()) as { count: number; ops: number }
                        assert.ok(body.count >= body.ops)
                    }
                })()
            )

            await Promise.all([...writerTasks, ...readerTasks])
            const elapsed_ms = Math.max(1, performance.now() - started)
            const total_reqs = 8 * 40 * 3
            const rps = Math.round((total_reqs * 1000) / elapsed_ms)

            const finalRes = await fetch(`${base}/count`)
            assert.equal(finalRes.status, 200)
            assert.deepEqual(await finalRes.json(), { count: 640, ops: 320 })
            console.log(`[S5a HTTP Gateway bench] reqs=${total_reqs} elapsed_ms=${Math.round(elapsed_ms)} rps=${rps}`)
        } finally {
            if (!exited) {
                child.kill('SIGTERM')
                await closed
            }
        }
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S5b-1 runtime E2E: immediate useEffect, Transaction FIFO ordering, nested Transaction, rollback discard, State/useRef mutation, and post-commit error propagation', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s5b1-effects-'))
    const project = join(directory, 'project')
    const addon_path = join(directory, 'app.node')

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'ledger.state.zx': `import { createState } from "std:state"

export type Ledger = {
    balance: u64,
    seen_in_effect: u64,
    dispatches: u64,
    trace: string
}

export const ledger = createState<Ledger>({
    name: "ledger",
    initialState: {
        balance: 0,
        seen_in_effect: 0,
        dispatches: 0,
        trace: ""
    },
    reducers: {
        counted: state => {
            state.dispatches += 1
        }
    }
})
`,
            'immediate.zx': `import { useEffect, useRef, useState } from "std:state"

import { ledger } from "./ledger.state"

export type Input = {
    run: bool,
    delta: u64
}

export type Output = u64

export default function (in: Input): Output {
    const [l, set_l] = useState(ledger)

    const imm_hits = useRef<u64>(0)
    const before = imm_hits.current
    const seen = l.balance

    useEffect(() => {
        if (in.run) {
            imm_hits.current += 1
            set_l(d => {
                d.balance += in.delta
                d.trace = \`\${d.trace}IMM:\${imm_hits.current}|\`
            })
        }
    })

    return before + seen * 0
}
`,
            'outer_first.zx': `import { useDispatch, useEffect, useRef, useState } from "std:state"

import { ledger } from "./ledger.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [l, set_l] = useState(ledger)

    const dispatch = useDispatch()
    const tx_hits = useRef<u64>(0)
    const hits_before = tx_hits.current
    const snap_before = l.balance

    set_l(d => {
        d.balance += in
    })

    useEffect(() => {
        set_l(d => {
            d.seen_in_effect = d.balance
            d.trace = \`\${d.trace}E1(\${snap_before}->\${d.balance})|\`
        })
    })

    useEffect(() => {
        tx_hits.current += 1
        dispatch(ledger.actions.counted())
        set_l(d => {
            d.trace = \`\${d.trace}E2|\`
        })
    })

    return hits_before
}
`,
            'inner_step.zx': `import { useEffect, useState } from "std:state"

import { ledger } from "./ledger.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const [l, set_l] = useState(ledger)

    set_l(d => {
        d.balance += in
    })

    useEffect(() => {
        set_l(d => {
            d.trace = \`\${d.trace}E3|\`
        })
    })

    return l.balance + in
}
`,
            'outer_tail.zx': `import { useEffect, useState } from "std:state"

import { ledger } from "./ledger.state"

export type Input = {
    fail_tx: bool,
    fail_effect: bool
}

export type Output = u64

export default function (in: Input): Output {
    const [l, set_l] = useState(ledger)

    const guard: u64[] = [7]

    useEffect(() => {
        const eff_xs: u64[] = [9]
        const mark = in.fail_effect ? eff_xs[1] : eff_xs[0]

        set_l(d => {
            d.trace = \`\${d.trace}E4:\${mark}|\`
        })
    })

    if (in.fail_tx) {
        return guard[1]
    }

    return l.balance
}
`,
            'inner_tx.rx': `<Module>
    <Args
        in={{ delta: u64, fail_inner: bool }}
        out={u64}
    />

    <State from="ledger" as="l" />

    <Transaction>
        <Call fn="inner_step" in={$in.delta} />
        <Call
            fn="outer_tail"
            in={{ fail_tx: $in.fail_inner, fail_effect: false }}
        />
    </Transaction>

    <Return value={$ctx.inner_step} />
</Module>
`,
            'snapshot.zx': `export type Input = {
    balance: u64,
    seen_in_effect: u64,
    dispatches: u64,
    trace: string
}

export type Output = Input

export default function (in: Input): Output {
    return in
}
`,
            'main.rx': `<Module>
    <Args
        in={{
            run_immediate: bool,
            imm_delta: u64,
            outer_delta: u64,
            inner_delta: u64,
            fail_inner: bool,
            fail_outer: bool,
            fail_effect: bool
        }}
        out={{
            imm_hits_before: u64,
            tx_hits_before: u64,
            balance: u64,
            seen_in_effect: u64,
            dispatches: u64,
            trace: string
        }}
    />

    <State from="ledger" as="l" />

    <Call
        fn="immediate"
        in={{
            run: $in.run_immediate,
            delta: $in.imm_delta
        }}
    />

    <Transaction>
        <Call fn="outer_first" in={$in.outer_delta} />

        <Call
            module="inner_tx"
            in={{
                delta: $in.inner_delta,
                fail_inner: $in.fail_inner
            }}
        />

        <Call
            fn="outer_tail"
            in={{
                fail_tx: $in.fail_outer,
                fail_effect: $in.fail_effect
            }}
        />
    </Transaction>

    <Call
        fn="snapshot"
        in={{
            balance: $state.l.ledger.balance,
            seen_in_effect: $state.l.ledger.seen_in_effect,
            dispatches: $state.l.ledger.dispatches,
            trace: $state.l.ledger.trace
        }}
    />

    <Return
        value={{
            imm_hits_before: $ctx.immediate,
            tx_hits_before: $ctx.outer_first,
            balance: $ctx.snapshot.balance,
            seen_in_effect: $ctx.snapshot.seen_in_effect,
            dispatches: $ctx.snapshot.dispatches,
            trace: $ctx.snapshot.trace
        }}
    />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon_path], project)

        const loaded = require(addon_path) as {
            execute: (input: {
                run_immediate: boolean
                imm_delta: bigint
                outer_delta: bigint
                inner_delta: bigint
                fail_inner: boolean
                fail_outer: boolean
                fail_effect: boolean
            }) => {
                imm_hits_before: bigint
                tx_hits_before: bigint
                balance: bigint
                seen_in_effect: bigint
                dispatches: bigint
                trace: string
            }
        }

        // 1. Nested tx inner failure discards all effects (outer + inner); balance unchanged
        assert.throws(() =>
            loaded.execute({
                run_immediate: false,
                imm_delta: 0n,
                outer_delta: 10n,
                inner_delta: 5n,
                fail_inner: true,
                fail_outer: false,
                fail_effect: false
            })
        )

        // 2. Inner succeeds, outer fails: nested commit does NOT drain early; outer rollback discards E1/E2/E3
        assert.throws(() =>
            loaded.execute({
                run_immediate: false,
                imm_delta: 0n,
                outer_delta: 10n,
                inner_delta: 5n,
                fail_inner: false,
                fail_outer: true,
                fail_effect: false
            })
        )

        // 3. Immediate effect outside Transaction + nested Transaction commit drains FIFO E1 -> E2 -> E3 -> E4
        const r3 = loaded.execute({
            run_immediate: true,
            imm_delta: 3n,
            outer_delta: 20n,
            inner_delta: 7n,
            fail_inner: false,
            fail_outer: false,
            fail_effect: false
        })

        assert.deepEqual(r3, {
            imm_hits_before: 0n,
            tx_hits_before: 0n,
            balance: 30n,
            seen_in_effect: 30n,
            dispatches: 1n,
            trace: 'IMM:1|E1(3->30)|E2|E3|E4:9|E4:9|'
        })

        // 4. Subsequent call observes persisted useRef hits (1) and committed state; effect failure after commit keeps committed balance (+10 +5 -> 45)
        assert.throws(() =>
            loaded.execute({
                run_immediate: false,
                imm_delta: 0n,
                outer_delta: 10n,
                inner_delta: 5n,
                fail_inner: false,
                fail_outer: false,
                fail_effect: true
            })
        )

        // Note E1/E2/E3 ran before E4 threw, and main balance (45) + E1/E2/E3 mutations stayed committed while E4 threw!
        const r5 = loaded.execute({
            run_immediate: true,
            imm_delta: 1n,
            outer_delta: 4n,
            inner_delta: 0n,
            fail_inner: false,
            fail_outer: false,
            fail_effect: false
        })

        assert.deepEqual(r5, {
            imm_hits_before: 1n,
            tx_hits_before: 2n,
            balance: 50n,
            seen_in_effect: 50n,
            dispatches: 3n,
            trace: 'IMM:1|E1(3->30)|E2|E3|E4:9|E4:9|E1(30->45)|E2|E3|E4:9|IMM:2|E1(46->50)|E2|E3|E4:9|E4:9|'
        })
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S5b-1 CLI runtime E2E: ReadOnly / ref-only Transaction and standalone useEffect execute std:fs on commit and discard on rollback', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s5b1-ro-cli-'))
    const project = join(directory, 'project')
    const execution = join(directory, 'run')
    const application = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')

    try {
        mkdirSync(project)
        mkdirSync(execution)

        writeProjectFiles(project, {
            'config.state.zx': `import { createState } from "std:state"

export type Config = {
    code: u64
}

export const config = createState<Config>({
    name: "config",
    initialState: { code: 42 }
})
`,
            'ro_imm_writer.zx': `import fs from "std:fs"
import { useEffect, useRef, useState } from "std:state"

import { config } from "./config.state"

export type Input = {
    path: string,
    tag: string
}

export type Output = u64

export default function (in: Input): Output {
    const [cfg, _] = useState(config)

    const counter = useRef<u64>(0)
    const code = cfg.code
    const next_count = counter.current + 1

    counter.current = next_count

    useEffect(() => {
        fs.writeText({
            path: in.path,
            text: \`\${in.tag}:\${code}:ref=\${next_count}\`
        })
    })

    return next_count
}
`,
            'ro_tx_writer.zx': `import fs from "std:fs"
import { useEffect, useRef, useState } from "std:state"

import { config } from "./config.state"

export type Input = {
    path: string,
    tag: string
}

export type Output = u64

export default function (in: Input): Output {
    const [cfg, _] = useState(config)

    const counter = useRef<u64>(0)
    const code = cfg.code
    const next_count = counter.current + 1

    counter.current = next_count

    useEffect(() => {
        fs.writeText({
            path: in.path,
            text: \`\${in.tag}:\${code}:ref=\${next_count}\`
        })
    })

    return next_count
}
`,
            'guard.zx': `export type Input = bool

export type Output = u64

export default function (in: Input): Output {
    const xs: u64[] = [1]

    if (in) {
        return xs[1]
    }

    return xs[0]
}
`,
            'main.rx': `<Module>
    <Args
        in={{
            tx_path: string,
            imm_path: string,
            fail: bool
        }}
        out={u64}
    />

    <State from="config" as="c" />

    <Call
        fn="ro_imm_writer"
        in={{
            path: $in.imm_path,
            tag: "imm"
        }}
    />

    <Transaction>
        <Call
            fn="ro_tx_writer"
            in={{
                path: $in.tx_path,
                tag: "tx"
            }}
        />

        <Call fn="guard" in={$in.fail} />
    </Transaction>

    <Return value={$ctx.ro_tx_writer} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--out', application], project)

        const immFail = join(execution, 'imm_on_tx_fail.txt')
        const txFail = join(execution, 'tx_rolled_back.txt')
        const failRes = spawnSync(application, [JSON.stringify({ tx_path: txFail, imm_path: immFail, fail: true })], {
            cwd: execution,
            encoding: 'utf8',
            timeout: 30_000
        })

        assert.notEqual(failRes.status, 0)
        // Immediate call outside Transaction already committed & ran before Transaction aborted
        assert.equal(readFileSync(immFail, 'utf8'), 'imm:42:ref=1')
        // Queued effect inside ReadOnly/ref-only Transaction was discarded on rollback
        assert.equal(readdirSync(execution).includes('tx_rolled_back.txt'), false)

        const immOk = join(execution, 'imm_ok.txt')
        const txOk = join(execution, 'tx_ok.txt')
        const out = runCommand(
            application,
            [JSON.stringify({ tx_path: txOk, imm_path: immOk, fail: false })],
            execution
        )

        assert.equal(JSON.parse(out), 1)
        assert.equal(readFileSync(immOk, 'utf8'), 'imm:42:ref=1')
        assert.equal(readFileSync(txOk, 'utf8'), 'tx:42:ref=1')
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S5b-2 runtime E2E: Emit, Dispatch, useEmit/useDispatch, chained listener DAG, and Transaction commit/rollback', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s5b2-node-'))
    const project = join(directory, 'project')
    const addon_path = join(directory, 'app.node')

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'counter.state.zx': `import { createAction, createListener, createState, useDispatch, useState } from "std:state"

export type Counter = {
    count: u64,
    trace: string
}

export const ping = createAction<u64>("ping")
export const notify_only = createAction<u64>("notify_only")

export const counter = createState<Counter>({
    name: "counter",
    initialState: {
        count: 0,
        trace: ""
    },
    reducers: {
        bumped: (state, delta: u64) => {
            state.count += delta
        },
        append_trace: (state, entry: string) => {
            state.trace = \`\${state.trace}\${entry}|\`
        }
    },
    extraReducers: {
        "ping": (state, val: u64) => {
            state.count += val
            state.trace = \`\${state.trace}extra_ping:\${val}|\`
        }
    }
})

export const on_bumped = createListener({
    on: counter.actions.bumped,
    run: delta => {
        const [c, _] = useState(counter)
        const { append_trace } = useDispatch(counter)

        append_trace(\`on_bumped:\${delta}@c=\${c.count}\`)
    }
})
`,
            'chain.listener.zx': `import { createListener, useDispatch, useEmit } from "std:state"

import { counter, notify_only, ping } from "./counter.state"

export const on_ready_1 = createListener<u64>({
    on: "ready",
    run: v => {
        const { append_trace } = useDispatch(counter)

        append_trace(\`ready1:\${v}\`)
    }
})

export const on_ready_2 = createListener<u64>({
    on: "ready",
    run: v => {
        const dispatch = useDispatch()

        dispatch(counter.actions.append_trace(\`ready2:\${v}\`))
    }
})

export const on_a = createListener<u64>({
    on: "stepA",
    run: v => {
        const emit = useEmit()
        const { append_trace } = useDispatch(counter)

        append_trace(\`A:\${v}\`)
        emit("stepB", v + 1)
    }
})

export const on_b = createListener<u64>({
    on: "stepB",
    run: v => {
        const dispatch = useDispatch()
        const { append_trace } = useDispatch(counter)

        append_trace(\`B:\${v}\`)
        dispatch(ping(v + 2))
    }
})

export const on_ping = createListener({
    on: ping,
    run: v => {
        const { append_trace } = useDispatch(counter)

        append_trace(\`L_ping:\${v}\`)
    }
})

export const on_notify = createListener({
    on: notify_only,
    run: v => {
        const { append_trace } = useDispatch(counter)

        append_trace(\`notify:\${v}\`)
    }
})

export const on_after_effect = createListener<u64>({
    on: "afterEffect",
    run: v => {
        const { append_trace } = useDispatch(counter)

        append_trace(\`afterEffect:\${v}\`)
    }
})
`,
            'worker.zx': `import { useDispatch, useEffect, useEmit } from "std:state"

import { counter, notify_only } from "./counter.state"

export type Input = {
    delta: u64,
    fail: bool
}

export type Output = u64

export default function (in: Input): Output {
    const emit = useEmit()
    const dispatch = useDispatch()

    const { append_trace } = useDispatch(counter)

    const guard: u64[] = [1]

    emit("stepA", in.delta)

    if (in.delta > 0) {
        dispatch(notify_only(in.delta * 10))
    }

    useEffect(() => {
        emit("afterEffect", in.delta + 100)
        append_trace("eff")
    })

    if (in.fail) {
        return guard[1]
    }

    return in.delta
}
`,
            'snapshot.zx': `export type Input = {
    count: u64,
    trace: string
}

export type Output = Input

export default function (in: Input): Output {
    return in
}
`,
            'main.rx': `<Module>
    <Args
        in={{
            ready_val: u64,
            delta: u64,
            fail: bool
        }}
        out={{
            count: u64,
            trace: string
        }}
    />

    <State from="counter" as="c" />

    <Emit event="unheard" value={1} />
    <Emit event="ready" value={$in.ready_val} />

    <Transaction>
        <Dispatch action="c.counter.bumped" payload={$in.delta} />

        <Call
            fn="worker"
            in={{
                delta: $in.delta,
                fail: $in.fail
            }}
        />
    </Transaction>

    <Call
        fn="snapshot"
        in={{
            count: $state.c.counter.count,
            trace: $state.c.counter.trace
        }}
    />

    <Return value={$ctx.snapshot} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon_path], project)

        const loaded = require(addon_path) as {
            execute: (input: { ready_val: bigint; delta: bigint; fail: boolean }) => {
                count: bigint
                trace: string
            }
        }

        // 1. Failing Transaction rolls back Dispatch state & discards queued listeners (pre-tx Emit still ran)
        assert.throws(() => loaded.execute({ ready_val: 7n, delta: 5n, fail: true }))

        // 2. Clean commit sees count started at 0 (rollback verified) -> +5 +8 (ping) = 13 and deterministic trace
        const res = loaded.execute({ ready_val: 8n, delta: 5n, fail: false })

        assert.equal(res.count, 13n)
        assert.equal(
            res.trace,
            'ready1:7|ready2:7|ready1:8|ready2:8|on_bumped:5@c=5|A:5|B:6|extra_ping:8|L_ping:8|notify:50|eff|afterEffect:105|'
        )
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S5b-2 CLI runtime E2E: Emit and useEmit listeners execute std:fs on commit and discard on Transaction rollback', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s5b2-cli-'))
    const project = join(directory, 'project')
    const execution = join(directory, 'run')
    const application = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')

    try {
        mkdirSync(project)
        mkdirSync(execution)

        writeProjectFiles(project, {
            'config.state.zx': `import { createState } from "std:state"

export type Config = {
    code: u64
}

export const config = createState<Config>({
    name: "config",
    initialState: { code: 42 }
})
`,
            'audit.listener.zx': `import fs from "std:fs"
import { createListener } from "std:state"

export type AuditMsg = {
    path: string,
    text: string
}

export const on_write_audit = createListener<AuditMsg>({
    on: "write_audit",
    run: msg => {
        fs.writeText({
            path: msg.path,
            text: msg.text
        })
    }
})
`,
            'tx_worker.zx': `import { useEmit } from "std:state"

export type Input = {
    path: string,
    text: string,
    fail: bool
}

export type Output = u64

export default function (in: Input): Output {
    const emit = useEmit()
    const guard: u64[] = [1]

    emit("write_audit", {
        path: in.path,
        text: in.text
    })

    if (in.fail) {
        return guard[1]
    }

    return 42
}
`,
            'main.rx': `<Module>
    <Args
        in={{
            imm_path: string,
            tx_path: string,
            fail: bool
        }}
        out={u64}
    />

    <State from="config" as="c" />

    <Emit
        event="write_audit"
        value={{
            path: $in.imm_path,
            text: "immediate"
        }}
    />

    <Transaction>
        <Call
            fn="tx_worker"
            in={{
                path: $in.tx_path,
                text: "committed",
                fail: $in.fail
            }}
        />
    </Transaction>

    <Return value={$ctx.tx_worker} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--out', application], project)

        const immFail = join(execution, 'imm_on_fail.txt')
        const txFail = join(execution, 'tx_rolled_back.txt')
        const failRes = spawnSync(application, [JSON.stringify({ imm_path: immFail, tx_path: txFail, fail: true })], {
            cwd: execution,
            encoding: 'utf8',
            timeout: 30_000
        })

        assert.notEqual(failRes.status, 0)
        assert.equal(readFileSync(immFail, 'utf8'), 'immediate')
        assert.equal(readdirSync(execution).includes('tx_rolled_back.txt'), false)

        const immOk = join(execution, 'imm_ok.txt')
        const txOk = join(execution, 'tx_ok.txt')
        const out = runCommand(
            application,
            [JSON.stringify({ imm_path: immOk, tx_path: txOk, fail: false })],
            execution
        )

        assert.equal(JSON.parse(out), 42)
        assert.equal(readFileSync(immOk, 'utf8'), 'immediate')
        assert.equal(readFileSync(txOk, 'utf8'), 'committed')
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S5c Gateway E2E: useRequest, useSignal disconnect abort, useDeadline, Route timeout_ms 504, and outbound http clamp', async () => {
    const { createServer: createHttpServer } = await import('node:http')
    const { createConnection, createServer } = await import('node:net')
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s5c-gateway-'))
    const project = join(directory, 'project')
    const binary = join(directory, process.platform === 'win32' ? 's5c_gw.exe' : 's5c_gw')

    const reservation = createServer()
    await new Promise<void>((resolveReady, rejectReady) => {
        reservation.once('error', rejectReady)
        reservation.listen(0, '127.0.0.1', resolveReady)
    })
    const gwAddr = reservation.address()
    assert.ok(gwAddr && typeof gwAddr !== 'string')
    const gwPort = gwAddr.port
    await new Promise<void>((resolveClose, rejectClose) =>
        reservation.close(err => (err ? rejectClose(err) : resolveClose()))
    )

    const slowUpstream = createHttpServer((_req, res) => {
        const timer = globalThis.setTimeout(() => {
            if (!res.destroyed && !res.writableEnded) {
                res.writeHead(200, { 'content-type': 'text/plain' })
                res.end('late')
            }
        }, 4000)
        res.on('close', () => clearTimeout(timer))
    })
    await new Promise<void>((resolveReady, rejectReady) => {
        slowUpstream.once('error', rejectReady)
        slowUpstream.listen(0, '127.0.0.1', resolveReady)
    })
    const upAddr = slowUpstream.address()
    assert.ok(upAddr && typeof upAddr !== 'string')
    const slowUrl = `http://127.0.0.1:${upAddr.port}/slow`

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'aborts.state.zx': `import { createSelector, createState } from "std:state"

export type Aborts = {
    count: u64
}

export const aborts = createState<Aborts>({
    name: "aborts",
    initialState: { count: 0 },
    reducers: {
        recorded: state => {
            state.count += 1
        }
    }
})

export const select_aborts = createSelector(aborts, s => s.count)
`,
            'inspect_meta.zx': `import encoding from "std:encoding"
import { useRequest } from "std:http"
import { useSignal } from "std:process"

export type Input = void

export type Output = {
    method: string,
    path: string,
    query: string,
    req_id: string,
    header_count: u64,
    aborted: bool
}

export default function (in: Input): Output {
    const req = useRequest()
    const signal = useSignal()

    const hdr = req.header("x-req-id")
    const req_id = hdr.is_not_null ? encoding.decodeUtf8(hdr) : ""

    return {
        method: req.method(),
        path: req.path(),
        query: req.query(),
        req_id,
        header_count: req.headers().length,
        aborted: signal.isAborted()
    }
}
`,
            'inspect_deadline.zx': `import { useDeadline } from "std:time"

export type Input = void

export type Output = {
    expired: bool,
    has_remaining: bool,
    remaining_ms: u64,
    has_deadline: bool
}

export default function (in: Input): Output {
    const deadline = useDeadline()

    const rem = deadline.remainingMs()
    const dl = deadline.deadlineNs()

    return {
        expired: deadline.isExpired(),
        has_remaining: rem.is_not_null,
        remaining_ms: rem.or_zero,
        has_deadline: dl.is_not_null
    }
}
`,
            'inspect_svc.rx': `<Module>
    <Args
        in={void}
        out={{
            method: string,
            path: string,
            query: string,
            req_id: string,
            header_count: u64,
            aborted: bool,
            expired: bool,
            has_remaining: bool,
            remaining_ms: u64,
            has_deadline: bool
        }}
    />

    <Parallel>
        <Call fn="inspect_meta" in={$in} />
        <Call fn="inspect_deadline" in={$in} />
    </Parallel>

    <Return
        value={{
            method: $ctx.inspect_meta.method,
            path: $ctx.inspect_meta.path,
            query: $ctx.inspect_meta.query,
            req_id: $ctx.inspect_meta.req_id,
            header_count: $ctx.inspect_meta.header_count,
            aborted: $ctx.inspect_meta.aborted,
            expired: $ctx.inspect_deadline.expired,
            has_remaining: $ctx.inspect_deadline.has_remaining,
            remaining_ms: $ctx.inspect_deadline.remaining_ms,
            has_deadline: $ctx.inspect_deadline.has_deadline
        }}
    />
</Module>
`,
            'slow_sleep.zx': `import clock from "std:time"

export type Input = void

export type Output = string

export default function (in: Input): Output {
    clock.sleepMs(2000)

    return "awake"
}
`,
            'slow_http.zx': `import http from "std:http"
import { Method } from "std:http"

export type Input = void

export type Output = u16

export default function (in: Input): Output {
    const resp = http.request({
        url: "${slowUrl}",
        method: Method.Get,
        headers: [],
        body: null,
        max_body_bytes: 4096,
        max_header_bytes: 4096,
        timeout_ms: 5000,
        max_redirects: 0
    })

    return resp.status
}
`,
            'wait_abort.zx': `import { useSignal } from "std:process"
import { useDispatch } from "std:state"
import clock from "std:time"

import { aborts } from "./aborts.state"

export type Input = void

export type Output = bool

export default function (in: Input): Output {
    const signal = useSignal()

    const { recorded } = useDispatch(aborts)

    const start = clock.monotonicNs()

    const detected = loop({
        seen: signal.isAborted()
    }, {
        while: state => !state.seen && clock.monotonicNs() - start < 3000000000,
        next: state => {
            state.seen = signal.isAborted()
        },
        return: state => state.seen
    })

    if (detected) {
        recorded()
    }

    return detected
}
`,
            'abort_count.zx': `import { useSelector } from "std:state"

import { select_aborts } from "./aborts.state"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    const count = useSelector(select_aborts)

    return count
}
`,
            'slow_sleep.rx': `<Module>
    <Args in={void} out={string} />
    <Call fn="slow_sleep" in={$in} />
    <Return value={$ctx.slow_sleep} />
</Module>
`,
            'slow_http.rx': `<Module>
    <Args in={void} out={u16} />
    <Call fn="slow_http" in={$in} />
    <Return value={$ctx.slow_http} />
</Module>
`,
            'wait_abort.rx': `<Module>
    <Args in={void} out={bool} />
    <State from="aborts" as="aborts" />
    <Call fn="wait_abort" in={$in} />
    <Return value={$ctx.wait_abort} />
</Module>
`,
            'abort_count.rx': `<Module>
    <Args in={void} out={u64} />
    <State from="aborts" as="aborts" />
    <Call fn="abort_count" in={$in} />
    <Return value={$ctx.abort_count} />
</Module>
`,
            'main.gateway.rx': `<Gateway name="s5c_gw" listen="127.0.0.1:${gwPort}" max_header_bytes={4096} max_body_bytes={4096} timeout_ms={5000}>
    <Route method="GET" path="/inspect" service="inspect_svc" />
    <Route method="GET" path="/timeout-sleep" service="slow_sleep" timeout_ms={150} />
    <Route method="GET" path="/timeout-http" service="slow_http" timeout_ms={150} />
    <Route method="GET" path="/abort" service="wait_abort" timeout_ms={0} />
    <Route method="GET" path="/abort-count" service="abort_count" />
</Gateway>
`
        })

        runCommand(compiler, ['build', 'main.gateway.rx', '--optimize', 'fast', '--out', binary], project)

        const child = spawn(binary, [], { cwd: project, stdio: ['ignore', 'pipe', 'pipe'] })
        const errors: Array<Buffer> = []
        let exited = false
        const closed = new Promise<void>((resExit, rejExit) => {
            child.on('error', rejExit)
            child.on('close', () => {
                exited = true
                resExit()
            })
        })
        child.stderr.on('data', (chunk: Buffer) => errors.push(chunk))

        try {
            const startupDeadline = Date.now() + 15_000
            while (true) {
                assert.equal(exited, false, Buffer.concat(errors).toString())
                const ready = await new Promise<boolean>((resReady, rejReady) => {
                    const sock = createConnection({ host: '127.0.0.1', port: gwPort })
                    sock.on('connect', () => {
                        sock.end()
                        resReady(true)
                    })
                    sock.on('error', (err: NodeJS.ErrnoException) =>
                        err.code === 'ECONNREFUSED' ? resReady(false) : rejReady(err)
                    )
                })
                if (ready) break
                assert.ok(Date.now() < startupDeadline, 'S5c HTTP Gateway startup timed out')
                await setTimeout(25)
            }

            const base = `http://127.0.0.1:${gwPort}`

            // 1. /inspect reads Request, Signal, and Deadline across Parallel branches
            const inspectRes = await fetch(`${base}/inspect?foo=bar&n=1`, {
                headers: { 'X-Req-Id': 'trace-s5c-42' }
            })
            assert.equal(inspectRes.status, 200)
            const inspectBody = (await inspectRes.json()) as {
                method: string
                path: string
                query: string
                req_id: string
                header_count: number
                aborted: boolean
                expired: boolean
                has_remaining: boolean
                remaining_ms: number
                has_deadline: boolean
            }
            assert.equal(inspectBody.method, 'GET')
            assert.equal(inspectBody.path, '/inspect')
            assert.equal(inspectBody.query, 'foo=bar&n=1')
            assert.equal(inspectBody.req_id, 'trace-s5c-42')
            assert.ok(inspectBody.header_count >= 1)
            assert.equal(inspectBody.aborted, false)
            assert.equal(inspectBody.expired, false)
            assert.equal(inspectBody.has_remaining, true)
            assert.ok(inspectBody.remaining_ms > 0 && inspectBody.remaining_ms <= 5000)
            assert.equal(inspectBody.has_deadline, true)

            // 2. /timeout-sleep clamps 2000ms sleep to 150ms route timeout -> 504
            const sleepStart = performance.now()
            const sleepRes = await fetch(`${base}/timeout-sleep`)
            const sleepElapsed = performance.now() - sleepStart
            assert.equal(sleepRes.status, 504)
            assert.equal(await sleepRes.text(), 'request deadline exceeded')
            assert.ok(sleepElapsed < 1500, `expected < 1500ms, got ${sleepElapsed}ms`)

            // 3. /timeout-http clamps 5000ms http.request to 150ms route timeout -> 504
            const httpStart = performance.now()
            const httpRes = await fetch(`${base}/timeout-http`)
            const httpElapsed = performance.now() - httpStart
            assert.equal(httpRes.status, 504)
            assert.equal(await httpRes.text(), 'request deadline exceeded')
            assert.ok(httpElapsed < 1500, `expected < 1500ms, got ${httpElapsed}ms`)

            // 4. /abort detects socket close mid-flight and records State abort count
            await new Promise<void>((resConn, rejConn) => {
                const sock = createConnection({ host: '127.0.0.1', port: gwPort }, () => {
                    sock.write('GET /abort HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n', () => {
                        globalThis.setTimeout(() => {
                            sock.destroy()
                            resConn()
                        }, 60)
                    })
                })
                sock.once('error', rejConn)
            })

            const countDeadline = Date.now() + 3000
            let aborts = 0
            while (Date.now() < countDeadline) {
                const r = await fetch(`${base}/abort-count`)
                assert.equal(r.status, 200)
                aborts = (await r.json()) as number
                if (aborts >= 1) break
                await setTimeout(30)
            }
            assert.ok(aborts >= 1, `expected abort count >= 1, got ${aborts}`)
        } finally {
            if (!exited) {
                child.kill('SIGTERM')
                await closed
            }
        }
    } finally {
        await new Promise<void>(resolveClose => slowUpstream.close(() => resolveClose()))
        rmSync(directory, { recursive: true, force: true })
    }
})

test('S5c CLI E2E: useSignal observes SIGTERM outside Gateway and exits cleanly', async () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-s5c-cli-'))
    const project = join(directory, 'project')
    const readyFile = join(directory, 'ready.txt')
    const application = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'main_entry.rx':
                '<Module>\n    <Call fn="main" in={$in} />\n\n    <Return value={$ctx.main} />\n</Module>\n',
            'main.zx': `import fs from "std:fs"
import { useSignal } from "std:process"
import clock from "std:time"

export type Input = string

export type Output = string

export default function (in: Input): Output {
    const signal = useSignal()

    const initial = signal.isAborted()

    fs.writeText({
        path: in,
        text: "ready"
    })

    const start = clock.monotonicNs()

    const aborted = loop({
        seen: initial
    }, {
        while: state => !state.seen && clock.monotonicNs() - start < 5000000000,
        next: state => {
            state.seen = signal.isAborted()
        },
        return: state => state.seen
    })

    return aborted ? "aborted" : "timeout"
}
`
        })

        runCommand(compiler, ['build', 'main_entry.rx', '--out', application], project)

        const child = spawn(application, [JSON.stringify(readyFile)], {
            cwd: directory,
            stdio: ['ignore', 'pipe', 'pipe']
        })
        const stdoutChunks: Array<Buffer> = []
        const stderrChunks: Array<Buffer> = []
        child.stdout.on('data', (chunk: Buffer) => stdoutChunks.push(chunk))
        child.stderr.on('data', (chunk: Buffer) => stderrChunks.push(chunk))

        const exited = new Promise<{ code: number | null; signal: NodeJS.Signals | null }>((resExit, rejExit) => {
            child.on('error', rejExit)
            child.on('close', (code, sig) => resExit({ code, signal: sig }))
        })

        const readyDeadline = Date.now() + 10_000
        while (!readdirSync(directory).includes('ready.txt')) {
            assert.ok(Date.now() < readyDeadline, 'CLI app did not write ready marker in time')
            await setTimeout(20)
        }

        child.kill('SIGTERM')
        const result = await exited

        assert.equal(result.signal, null, Buffer.concat(stderrChunks).toString())
        assert.equal(result.code, 0, Buffer.concat(stderrChunks).toString())
        assert.equal(JSON.parse(Buffer.concat(stdoutChunks).toString()), 'aborted')
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('SR-1 Zig host runtime E2E: deterministic 1:1 LIFO defer, throw unwind, loop per-iteration & state overwrite, factory transfer & guard, early dispose, composites, mut overwrite, and RX $ctx LIFO disposal', () => {
    if (!zig_exe || !ref_host_gen) return

    const directory = mkdtempSync(join(tmpdir(), 'zxc-sr1-runtime-'))
    const project = join(directory, 'project')
    const gen = join(directory, 'gen')

    try {
        mkdirSync(project)
        mkdirSync(gen)

        writeProjectFiles(project, {
            'db.d.zx': `export enum Error {
    Boom
}

export declare ref Stream {
    ownership: owned,
    dispose: closeStream,
    sync: false
}

export declare function openStream(id: u64): Stream
export declare function tryOpenStream(id: u64, fail: bool): Stream throws { Boom }
export declare function closeStream(s: Stream): void
export declare function readStream(s: Stream): u64
export declare function activeCount(): u64
`,
            'ui.d.zx': `export declare ref Window {
    ownership: borrowed
}

export declare function winMagic(w: Window): u64
`,
            'db.state.zx': `import { createState } from "std:state"

export const counter = createState({
    name: "counter",
    initialState: { runs: 0 }
})
`,
            'open_first.zx': `import { openStream } from "zig:db"

import type { Stream } from "zig:db"

export type Input = u64

export type Output = Stream

export default function (in: Input): Output {
    return openStream(in)
}
`,
            'open_second.zx': `import { openStream } from "zig:db"

import type { Stream } from "zig:db"

export type Input = u64

export type Output = Stream

export default function (in: Input): Output {
    return openStream(in)
}
`,
            'combine_streams.zx': `import { readStream } from "zig:db"

import type { Stream } from "zig:db"

export type Input = { first: Stream, second: Stream }

export type Output = u64

export default function (in: Input): Output {
    return readStream(in.first) + readStream(in.second)
}
`,
            'rx_lifo.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="open_first" in={$in} />

    <Call fn="open_second" in={$in + 1} />

    <Call fn="combine_streams" in={{ first: $ctx.open_first, second: $ctx.open_second }} />

    <Return value={$ctx.combine_streams} />
</Module>
`,
            'use.zx': `import { useState } from "std:state"
import {
    activeCount,
    closeStream,
    openStream,
    readStream,
    tryOpenStream
} from "zig:db"

import { counter } from "./db.state"

import type { Stream } from "zig:db"

export type PairBox = { left: Stream, right: Stream }

export enum Choice {
    Live(Stream),
    Empty
}

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    if (in == 1) {
        return runLifoNormal()
    }

    if (in == 2) {
        return runLifoThrow()
    }

    if (in == 3) {
        return runLoopPerIteration()
    }

    if (in == 4) {
        const s = factoryMake(50, false)

        return readStream(s)
    }

    if (in == 5) {
        const s = factoryMake(51, true)

        return readStream(s)
    }

    if (in == 6) {
        return runEarlyClose()
    }

    if (in == 7) {
        return runComposites()
    }

    if (in == 8) {
        return runMutOverwrite()
    }

    if (in == 9) {
        return runLoopOverwrite()
    }

    const [snap] = useState(counter)

    return snap.runs
}

function runLifoNormal(): u64 {
    const first = openStream(10)
    const second = openStream(20)
    const unused = openStream(30)

    return readStream(first) + readStream(second)
}

function runLifoThrow(): u64 {
    const first = openStream(11)
    const second = openStream(22)
    const sum = readStream(first) + readStream(second)

    if (sum.is_positive) {
        throw error.Boom
    }

    return sum
}

function runLoopPerIteration(): u64 {
    return loop({ i: 0, acc: 0, max_live: 0 }, {
        while: s => s.i < 4,
        next: s => {
            const h = openStream(100 + s.i)
            const live = activeCount()

            if (live > s.max_live) {
                s.max_live = live
            }

            s.acc += readStream(h)
            s.i += 1
        },
        return: s => s.acc * 10 + s.max_live
    })
}

function factoryMake(id: u64, fail_after: bool): Stream {
    const created = tryOpenStream(id, false)

    if (fail_after) {
        throw error.Boom
    }

    return created
}

function runEarlyClose(): u64 {
    const s = openStream(60)
    const v = readStream(s)

    closeStream(s)

    const live_after = activeCount()

    return v * 10 + live_after
}

function runComposites(): u64 {
    const opt_some: Stream? = openStream(71)
    const opt_none: Stream? = null
    const box: PairBox = { left: openStream(72), right: openStream(73) }
    const tup: [Stream, u64] = [openStream(74), 5]
    const choice: Choice = Choice.Live(openStream(75))
    const list: Stream[] = [openStream(76), openStream(77)]

    const a = opt_some.is_not_null ? readStream(opt_some) : 0
    const b = opt_none.is_not_null ? readStream(opt_none) : 0
    const c = readStream(box.left) + readStream(box.right) + readStream(tup.value)

    const d = match choice {
        Choice.Live(inner) => readStream(inner),
        Choice.Empty => 0
    }

    const e = readStream(list[0]) + readStream(list[1])

    return a + b + c + d + e
}

function runMutOverwrite(): u64 {
    const slot = openStream(91)

    mut cur = slot

    cur = openStream(92)
    cur = openStream(93)

    return readStream(slot) * 10 + activeCount()
}

function runLoopOverwrite(): u64 {
    return loop({ i: 0, cur: openStream(200) }, {
        while: s => s.i < 3,
        next: s => {
            s.cur = openStream(201 + s.i)
            s.i += 1
        },
        return: s => readStream(s.cur) * 10 + activeCount()
    })
}
`,
            'main.rx': `<Module>
    <Args in={u64} out={u64} />
    <State from="db" as="s" />

    <If on={$in == 10}>
        <Call module="rx_lifo" in={301} />

        <Return value={$ctx.rx_lifo} />
    </If>

    <Call fn="use" in={$in} />

    <Return value={$ctx.use} />
</Module>
`
        })

        runCommand(ref_host_gen, [gen, 'open_first.zx', 'open_second.zx', 'combine_streams.zx', 'rx_lifo.rx'], project)

        writeProjectFiles(gen, {
            'db.zig': `const std = @import("std");
const abi = @import("zxc_abi");

pub const Slot = struct {
    id: u64 = 0,
    closed: bool = false,
};

var slots: [128]Slot = undefined;
pub var open_count: u64 = 0;
pub var close_count: u64 = 0;
pub var closed_ids: [128]u64 = undefined;

pub fn reset() void {
    open_count = 0;
    close_count = 0;
}

pub fn openStream(id: u64) abi.native.@"zig:db".Stream {
    const idx: usize = @intCast(open_count);
    slots[idx] = .{ .id = id, .closed = false };
    open_count += 1;
    return @ptrCast(&slots[idx]);
}

pub fn tryOpenStream(id: u64, fail: bool) error{Boom}!abi.native.@"zig:db".Stream {
    if (fail) return error.Boom;
    return openStream(id);
}

pub fn closeStream(raw: abi.native.@"zig:db".Stream) void {
    const slot: *Slot = @ptrCast(@alignCast(raw));
    if (slot.closed) @panic("SR-1 double close detected!");
    slot.closed = true;
    closed_ids[@intCast(close_count)] = slot.id;
    close_count += 1;
}

pub fn readStream(raw: abi.native.@"zig:db".Stream) u64 {
    const slot: *const Slot = @ptrCast(@alignCast(raw));
    if (slot.closed) @panic("SR-1 use-after-close detected!");
    return slot.id;
}

pub fn activeCount() u64 {
    return open_count - close_count;
}
`,
            'ui.zig': `const abi = @import("zxc_abi");
pub fn winMagic(_: abi.native.@"zig:ui".Window) u64 {
    return 0;
}
`,
            'sr1_runtime_test.zig': `const std = @import("std");
const State = @import("zxc_state");
const db = @import("db");

fn execCase(state: *State, mode: u64) !u64 {
    var req = state.request();
    defer req.deinit();
    return req.execute(mode);
}

test "SR-1 runtime 1:1 LIFO disposal across normal, throw, loop, factory, early-close, composite, mut, and RX $ctx" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var state = State{ .arena = &arena };
    defer state.deinit();
    try state.initialize();

    // 1. Multi-handle LIFO + unused binding
    db.reset();
    try std.testing.expectEqual(@as(u64, 30), try execCase(&state, 1));
    try std.testing.expectEqual(@as(u64, 3), db.open_count);
    try std.testing.expectEqual(@as(u64, 3), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{ 30, 20, 10 }, db.closed_ids[0..3]);

    // 2. Mid-block throw unwinds in strict LIFO order with zero leak
    db.reset();
    try std.testing.expectError(error.Boom, execCase(&state, 2));
    try std.testing.expectEqual(@as(u64, 2), db.open_count);
    try std.testing.expectEqual(@as(u64, 2), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{ 22, 11 }, db.closed_ids[0..2]);

    // 3. Loop per-iteration immediate close (max_live == 1, NOT 4!)
    db.reset();
    try std.testing.expectEqual(@as(u64, (100 + 101 + 102 + 103) * 10 + 1), try execCase(&state, 3));
    try std.testing.expectEqual(@as(u64, 4), db.open_count);
    try std.testing.expectEqual(@as(u64, 4), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{ 100, 101, 102, 103 }, db.closed_ids[0..4]);

    // 4. Factory return ownership transfer (0 double-close, 1 close at caller exit)
    db.reset();
    try std.testing.expectEqual(@as(u64, 50), try execCase(&state, 4));
    try std.testing.expectEqual(@as(u64, 1), db.open_count);
    try std.testing.expectEqual(@as(u64, 1), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{50}, db.closed_ids[0..1]);

    // 5. Factory error before return triggers live-guard cleanup (0 leak)
    db.reset();
    try std.testing.expectError(error.Boom, execCase(&state, 5));
    try std.testing.expectEqual(@as(u64, 1), db.open_count);
    try std.testing.expectEqual(@as(u64, 1), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{51}, db.closed_ids[0..1]);

    // 6. Explicit early closeStream(s) closes immediately (activeCount == 0) with 0 double-close
    db.reset();
    try std.testing.expectEqual(@as(u64, 600), try execCase(&state, 6));
    try std.testing.expectEqual(@as(u64, 1), db.open_count);
    try std.testing.expectEqual(@as(u64, 1), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{60}, db.closed_ids[0..1]);

    // 7. Composite shapes (T?, struct, tuple, tagged union, list) recursive 1:1 disposal
    db.reset();
    try std.testing.expectEqual(@as(u64, 71 + 72 + 73 + 74 + 75 + 76 + 77), try execCase(&state, 7));
    try std.testing.expectEqual(@as(u64, 7), db.open_count);
    try std.testing.expectEqual(@as(u64, 7), db.close_count);

    // 8. mut slot overwrite closes old handles before each overwrite (activeCount == 1 during body)
    db.reset();
    try std.testing.expectEqual(@as(u64, 931), try execCase(&state, 8));
    try std.testing.expectEqual(@as(u64, 3), db.open_count);
    try std.testing.expectEqual(@as(u64, 3), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{ 91, 92, 93 }, db.closed_ids[0..3]);

    // 9. loop state overwrite closes old s.cur on each step + final s.cur on exit
    db.reset();
    try std.testing.expectEqual(@as(u64, 2031), try execCase(&state, 9));
    try std.testing.expectEqual(@as(u64, 4), db.open_count);
    try std.testing.expectEqual(@as(u64, 4), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{ 200, 201, 202, 203 }, db.closed_ids[0..4]);

    // 10. RX <Module> $ctx.* owned ref bindings dispose in LIFO order [302, 301]
    db.reset();
    try std.testing.expectEqual(@as(u64, 603), try execCase(&state, 10));
    try std.testing.expectEqual(@as(u64, 2), db.open_count);
    try std.testing.expectEqual(@as(u64, 2), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{ 302, 301 }, db.closed_ids[0..2]);
}
`
        })

        const manifest_lines = readFileSync(join(gen, 'manifest.tsv'), 'utf8')
            .trim()
            .split('\n')
            .filter(Boolean)
            .map(l => l.split('\t'))

        const mods: string[] = []
        const mod_deps = new Map<string, string[]>()
        for (const [owner, target] of manifest_lines) {
            if (owner === 'mod') {
                mods.push(target)
            } else {
                const list = mod_deps.get(owner) ?? []
                list.push(target)
                mod_deps.set(owner, list)
            }
        }

        const args = ['test', '-OReleaseSmall', '--dep', 'zxc_state', '--dep', 'db', '-Mroot=sr1_runtime_test.zig']
        for (const m of mods) {
            args.push('--dep', 'zxc_abi')
            for (const d of mod_deps.get(m) ?? []) args.push('--dep', d)
            args.push(`-M${m}=${m}.zig`)
        }
        args.push('--dep', 'zxc_abi')
        for (const d of mod_deps.get('entry') ?? []) args.push('--dep', d)
        args.push('-Mapplication=application.zig', '-Mzxc_abi=types.zig')
        args.push('--dep', 'zxc_abi', '-Mdb=db.zig')

        runCommand(zig_exe, args, gen)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('SR-2 Zig host runtime E2E: nested <Provider ref> value takeover & parameterized args, cross-submodule useRef, immediate LIFO close before post-Provider steps, early Return/throw unwind, global ref shadowing, and Parallel inner/outer sync', () => {
    if (!zig_exe || !ref_host_gen) return

    const directory = mkdtempSync(join(tmpdir(), 'zxc-sr2-runtime-'))
    const project = join(directory, 'project')
    const gen = join(directory, 'gen')

    try {
        mkdirSync(project)
        mkdirSync(gen)

        writeProjectFiles(project, {
            'db.d.zx': `export enum Error {
    Boom
}

export declare ref Stream {
    ownership: owned,
    dispose: closeStream,
    sync: false
}

export declare ref Pool {
    ownership: owned,
    dispose: closePool,
    sync: true
}

export declare function openStream(id: u64): Stream
export declare function nextAutoStream(): Stream
export declare function closeStream(s: Stream): void
export declare function readStream(s: Stream): u64
export declare function failOnStream(s: Stream): u64 throws { Boom }
export declare function activeCount(): u64
export declare function openPool(id: u64): Pool
export declare function closePool(p: Pool): void
export declare function readPool(p: Pool, add: u64): u64 concurrent
`,
            'ui.d.zx': `export declare ref Window {
    ownership: borrowed
}

export declare function winMagic(w: Window): u64
`,
            'db.state.zx': `import { createRef, createState } from "std:state"
import {
    closePool,
    closeStream,
    nextAutoStream,
    openPool,
    openStream
} from "zig:db"

import type { Pool, Stream } from "zig:db"

export const counter = createState({
    name: "counter",
    initialState: { runs: 0 }
})

export const current_tx = createRef<Stream>({
    dispose: closeStream
})

export const work_dir = createRef({
    init: (id: u64) => openStream(id),
    dispose: closeStream
})

export const shared_pool = createRef({
    init: (id: u64) => openPool(id),
    dispose: closePool
})

export const auto_stream = createRef({
    init: () => nextAutoStream(),
    dispose: closeStream
})
`,
            'begin_tx.zx': `import { openStream } from "zig:db"

import type { Stream } from "zig:db"

export type Input = u64

export type Output = Stream

export default function (in: Input): Output {
    return openStream(in)
}
`,
            'read_scoped.zx': `import { useRef } from "std:state"
import { readStream } from "zig:db"

import { current_tx, work_dir } from "./db.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const tx = useRef(current_tx)
    const dir = useRef(work_dir)

    return in + readStream(tx.current) + readStream(dir.current)
}
`,
            'maybe_fail.zx': `import { useRef } from "std:state"
import { failOnStream } from "zig:db"

import { work_dir } from "./db.state"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    const dir = useRef(work_dir)

    return try! failOnStream(dir.current)
}
`,
            'use.zx': `import { activeCount } from "zig:db"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    return activeCount()
}
`,
            'read_auto.zx': `import { useRef } from "std:state"
import { readStream } from "zig:db"

import { auto_stream } from "./db.state"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    const s = useRef(auto_stream)

    return readStream(s.current)
}
`,
            'read_work_and_pool.zx': `import { useRef } from "std:state"
import { readPool, readStream } from "zig:db"

import { shared_pool, work_dir } from "./db.state"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    const d = useRef(work_dir)
    const p = useRef(shared_pool)

    return readPool(p.current, readStream(d.current))
}
`,
            'sub_read.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="read_scoped" in={$in} />

    <Return value={$ctx.read_scoped} />
</Module>
`,
            'main.rx': `<Module>
    <Args in={u64} out={u64} />
    <State from="db" as="s" />

    <If on={$in == 1}>
        <Call fn="begin_tx" in={100} />

        <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
            <Provider ref="./db.state.work_dir" args={200}>
                <Call module="sub_read" in={5} />
            </Provider>
        </Provider>

        <Call fn="use" />

        <Return value={$ctx.sub_read * 10 + $ctx.use} />
    </If>

    <If on={$in == 2}>
        <Call fn="begin_tx" in={102} />

        <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
            <Provider ref="./db.state.work_dir" args={202}>
                <Call module="sub_read" in={0} />

                <If on={$in == 2}>
                    <Return value={$ctx.sub_read} />
                </If>
            </Provider>
        </Provider>

        <Return value={0} />
    </If>

    <If on={$in == 3}>
        <Call fn="begin_tx" in={103} />

        <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
            <Provider ref="./db.state.work_dir" args={203}>
                <Call fn="maybe_fail" />
            </Provider>
        </Provider>

        <Return value={$ctx.maybe_fail} />
    </If>

    <If on={$in == 4}>
        <Task name="before_shadow" out={$ctx.read_auto}>
            <Call fn="read_auto" />
        </Task>

        <Task name="during_shadow" out={$ctx.read_auto}>
            <Provider ref="./db.state.auto_stream">
                <Call fn="read_auto" />
            </Provider>
        </Task>

        <Call fn="read_auto" />

        <Return value={$ctx.task.before_shadow * 1000000 + $ctx.task.during_shadow * 1000 + $ctx.read_auto} />
    </If>

    <Provider ref="./db.state.shared_pool" args={500}>
        <Parallel>
            <Task name="t1">
                <Provider ref="./db.state.work_dir" args={701}>
                    <Call fn="read_work_and_pool" />

                    <Return value={$ctx.read_work_and_pool} />
                </Provider>
            </Task>

            <Task name="t2">
                <Provider ref="./db.state.work_dir" args={702}>
                    <Call fn="read_work_and_pool" />

                    <Return value={$ctx.read_work_and_pool} />
                </Provider>
            </Task>
        </Parallel>
    </Provider>

    <Call fn="use" />

    <Return value={($ctx.task.t1 + $ctx.task.t2) * 10 + $ctx.use} />
</Module>
`
        })

        runCommand(
            ref_host_gen,
            [
                gen,
                'begin_tx.zx',
                'read_scoped.zx',
                'maybe_fail.zx',
                'read_auto.zx',
                'read_work_and_pool.zx',
                'sub_read.rx'
            ],
            project
        )

        writeProjectFiles(gen, {
            'db.zig': `const std = @import("std");
const abi = @import("zxc_abi");

pub const Slot = struct {
    id: u64 = 0,
    closed: bool = false,
};

const SpinLock = struct {
    state: u32 = 0,
    pub fn lock(self: *SpinLock) void {
        while (@cmpxchgWeak(u32, &self.state, 0, 1, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }
    pub fn unlock(self: *SpinLock) void {
        @atomicStore(u32, &self.state, 0, .release);
    }
};

var mutex: SpinLock = .{};
var slots: [128]Slot = undefined;
var slot_cursor: usize = 0;
pub var open_count: u64 = 0;
pub var close_count: u64 = 0;
pub var closed_ids: [128]u64 = undefined;
pub var auto_seq: u64 = 900;

pub fn reset() void {
    mutex.lock();
    defer mutex.unlock();
    open_count = 0;
    close_count = 0;
}

fn allocHandle(id: u64) *Slot {
    mutex.lock();
    defer mutex.unlock();
    const idx = slot_cursor;
    slot_cursor += 1;
    slots[idx] = .{ .id = id, .closed = false };
    open_count += 1;
    return &slots[idx];
}

fn freeHandle(slot: *Slot) void {
    mutex.lock();
    defer mutex.unlock();
    if (slot.closed) @panic("SR-2 double close detected!");
    slot.closed = true;
    closed_ids[@intCast(close_count)] = slot.id;
    close_count += 1;
}

pub fn openStream(id: u64) abi.native.@"zig:db".Stream {
    return @ptrCast(allocHandle(id));
}

pub fn nextAutoStream() abi.native.@"zig:db".Stream {
    mutex.lock();
    auto_seq += 1;
    const id = auto_seq;
    mutex.unlock();
    return openStream(id);
}

pub fn closeStream(raw: abi.native.@"zig:db".Stream) void {
    freeHandle(@ptrCast(@alignCast(raw)));
}

pub fn readStream(raw: abi.native.@"zig:db".Stream) u64 {
    const slot: *const Slot = @ptrCast(@alignCast(raw));
    if (slot.closed) @panic("SR-2 use-after-close detected!");
    return slot.id;
}

pub fn failOnStream(raw: abi.native.@"zig:db".Stream) error{Boom}!u64 {
    _ = readStream(raw);
    return error.Boom;
}

pub fn activeCount() u64 {
    mutex.lock();
    defer mutex.unlock();
    return open_count - close_count;
}

pub fn openPool(id: u64) abi.native.@"zig:db".Pool {
    return @ptrCast(allocHandle(id));
}

pub fn closePool(raw: abi.native.@"zig:db".Pool) void {
    freeHandle(@ptrCast(@alignCast(raw)));
}

pub fn readPool(raw: abi.native.@"zig:db".Pool, add: u64) u64 {
    const slot: *const Slot = @ptrCast(@alignCast(raw));
    if (slot.closed) @panic("SR-2 pool use-after-close detected!");
    return slot.id + add;
}
`,
            'sr2_runtime_test.zig': `const std = @import("std");
const State = @import("zxc_state");
const db = @import("db");

fn execCase(state: *State, mode: u64) !u64 {
    var req = state.request();
    defer req.deinit();
    return req.execute(mode);
}

test "SR-2 runtime nested <Provider ref> LIFO disposal, early Return/throw unwind, global shadowing, and Parallel inner/outer sync" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    {
        var state = State{ .arena = &arena };
        defer state.deinit();
        try state.initialize();

        // 1. Nested <Provider ref> value takeover + parameterized args + cross-submodule useRef:
        // Both handles [200, 100] close immediately at </Provider> BEFORE check_active runs (active == 0)!
        db.reset();
        try std.testing.expectEqual(@as(u64, 3050), try execCase(&state, 1));
        try std.testing.expectEqual(@as(u64, 2), db.open_count);
        try std.testing.expectEqual(@as(u64, 2), db.close_count);
        try std.testing.expectEqualSlices(u64, &.{ 200, 100 }, db.closed_ids[0..2]);

        // 2. Early <Return /> inside nested <Provider ref> unwinds in reverse LIFO order [202, 102]
        db.reset();
        try std.testing.expectEqual(@as(u64, 304), try execCase(&state, 2));
        try std.testing.expectEqual(@as(u64, 2), db.open_count);
        try std.testing.expectEqual(@as(u64, 2), db.close_count);
        try std.testing.expectEqualSlices(u64, &.{ 202, 102 }, db.closed_ids[0..2]);

        // 3. Mid-block throw inside nested <Provider ref> unwinds in reverse LIFO order [203, 103]
        db.reset();
        try std.testing.expectError(error.Boom, execCase(&state, 3));
        try std.testing.expectEqual(@as(u64, 2), db.open_count);
        try std.testing.expectEqual(@as(u64, 2), db.close_count);
        try std.testing.expectEqualSlices(u64, &.{ 203, 103 }, db.closed_ids[0..2]);

        // 4. Local <Provider ref> shadowing global 0-arg createRef:
        // before=901 (global), during=902 (fresh scoped, closed at </Provider>!), after=901 (global still alive!)
        db.reset();
        try std.testing.expectEqual(@as(u64, 901_902_901), try execCase(&state, 4));
        try std.testing.expectEqual(@as(u64, 2), db.open_count);
        try std.testing.expectEqual(@as(u64, 1), db.close_count);
        try std.testing.expectEqualSlices(u64, &.{902}, db.closed_ids[0..1]);

        // 5. Outer sync: true <Provider ref> + Parallel inner isolated sync: false <Provider ref> per branch:
        // (500+701) + (500+702) = 2403; all 3 scoped handles close before check_active (only global 901 remains active -> active == 1, reset check: open=3, close=3!)
        db.reset();
        try std.testing.expectEqual(@as(u64, 24030), try execCase(&state, 5));
        try std.testing.expectEqual(@as(u64, 3), db.open_count);
        try std.testing.expectEqual(@as(u64, 3), db.close_count);
    }

    // After state.deinit(), global singleton 901 is also disposed!
    try std.testing.expectEqual(@as(u64, 4), db.close_count);
    try std.testing.expectEqual(@as(u64, 901), db.closed_ids[3]);
}
`
        })

        const manifest_lines = readFileSync(join(gen, 'manifest.tsv'), 'utf8')
            .trim()
            .split('\n')
            .filter(Boolean)
            .map(l => l.split('\t'))

        const mods: string[] = []
        const mod_deps = new Map<string, string[]>()
        for (const [owner, target] of manifest_lines) {
            if (owner === 'mod') {
                mods.push(target)
            } else {
                const list = mod_deps.get(owner) ?? []
                list.push(target)
                mod_deps.set(owner, list)
            }
        }

        const args = ['test', '-OReleaseSmall', '--dep', 'zxc_state', '--dep', 'db', '-Mroot=sr2_runtime_test.zig']
        for (const m of mods) {
            args.push('--dep', 'zxc_abi')
            for (const d of mod_deps.get(m) ?? []) args.push('--dep', d)
            args.push(`-M${m}=${m}.zig`)
        }
        args.push('--dep', 'zxc_abi')
        for (const d of mod_deps.get('entry') ?? []) args.push('--dep', d)
        args.push('-Mapplication=application.zig', '-Mzxc_abi=types.zig')
        args.push('--dep', 'zxc_abi', '-Mdb=db.zig')

        runCommand(zig_exe, args, gen)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('SR-2b Zig host runtime E2E: self-closing <Provider ref> applies across calls and disposes LIFO at block exit and before Else', () => {
    if (!zig_exe || !ref_host_gen) return

    const directory = mkdtempSync(join(tmpdir(), 'zxc-sr2b-runtime-'))
    const project = join(directory, 'project')
    const gen = join(directory, 'gen')

    try {
        mkdirSync(project)
        mkdirSync(gen)

        writeProjectFiles(project, {
            'db.d.zx': `export enum Error {
    Boom
}

export declare ref Stream {
    ownership: owned,
    dispose: closeStream,
    sync: false
}

export declare ref Pool {
    ownership: owned,
    dispose: closePool,
    sync: true
}

export declare function openStream(id: u64): Stream
export declare function nextAutoStream(): Stream
export declare function closeStream(s: Stream): void
export declare function readStream(s: Stream): u64
export declare function failOnStream(s: Stream): u64 throws { Boom }
export declare function activeCount(): u64
export declare function openPool(id: u64): Pool
export declare function closePool(p: Pool): void
export declare function readPool(p: Pool, add: u64): u64 concurrent
`,
            'ui.d.zx': `export declare ref Window {
    ownership: borrowed
}

export declare function winMagic(w: Window): u64
`,
            'db.state.zx': `import { createRef, createState } from "std:state"
import {
    closePool,
    closeStream,
    nextAutoStream,
    openPool,
    openStream
} from "zig:db"

import type { Pool, Stream } from "zig:db"

export const counter = createState({
    name: "counter",
    initialState: { runs: 0 }
})

export const current_tx = createRef<Stream>({
    dispose: closeStream
})

export const work_dir = createRef({
    init: (id: u64) => openStream(id),
    dispose: closeStream
})

export const shared_pool = createRef({
    init: (id: u64) => openPool(id),
    dispose: closePool
})

export const auto_stream = createRef({
    init: () => nextAutoStream(),
    dispose: closeStream
})
`,
            'begin_tx.zx': `import { openStream } from "zig:db"

import type { Stream } from "zig:db"

export type Input = u64

export type Output = Stream

export default function (in: Input): Output {
    return openStream(in)
}
`,
            'read_scoped.zx': `import { useRef } from "std:state"
import { readStream } from "zig:db"

import { current_tx, work_dir } from "./db.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const tx = useRef(current_tx)
    const dir = useRef(work_dir)

    return in + readStream(tx.current) + readStream(dir.current)
}
`,
            'maybe_fail.zx': `import { useRef } from "std:state"
import { failOnStream } from "zig:db"

import { work_dir } from "./db.state"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    const dir = useRef(work_dir)

    return try! failOnStream(dir.current)
}
`,
            'use.zx': `import { activeCount } from "zig:db"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    return activeCount()
}
`,
            'touch_work.zx': `import { useRef } from "std:state"
import { readStream } from "zig:db"

import { work_dir } from "./db.state"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    const d = useRef(work_dir)

    if (readStream(d.current) > 0) {
        return
    }
}
`,
            'sub_read.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="read_scoped" in={$in} />

    <Return value={$ctx.read_scoped} />
</Module>
`,
            'sc_basic.rx': `<Module>
    <Args in={u64} out={u64} />

    <Provider ref="./db.state.work_dir" args={300} />

    <Call fn="begin_tx" in={400} />

    <Provider ref="./db.state.current_tx" value={$ctx.begin_tx} />

    <Call module="sub_read" in={$in} />

    <Call fn="read_scoped" in={$ctx.sub_read} />

    <Return value={$ctx.read_scoped} />
</Module>
`,
            'void_mod.rx': `<Module>
    <Args in={u64} out={void} />

    <Provider ref="./db.state.work_dir" args={$in} />

    <Call fn="touch_work" />
</Module>
`,
            'main.rx': `<Module>
    <Args in={u64} out={u64} />
    <State from="db" as="s" />

    <If on={$in == 1}>
        <Call module="sc_basic" in={1} />

        <Call fn="use" />

        <Return value={$ctx.sc_basic * 10 + $ctx.use} />
    </If>

    <If on={$in == 2}>
        <If on={true}>
            <Provider ref="./db.state.work_dir" args={501} />

            <Call fn="touch_work" />

            <Else>
                <Return value={999} />
            </Else>
        </If>

        <Call fn="use" />

        <Return value={$ctx.use} />
    </If>

    <If on={$in == 3}>
        <Provider ref="./db.state.work_dir" args={302} />

        <Call fn="begin_tx" in={402} />

        <Provider ref="./db.state.current_tx" value={$ctx.begin_tx} />

        <Call module="sub_read" in={0} />

        <If on={$in == 3}>
            <Return value={$ctx.sub_read} />
        </If>

        <Return value={0} />
    </If>

    <If on={$in == 4}>
        <Provider ref="./db.state.work_dir" args={303} />

        <Call fn="begin_tx" in={403} />

        <Provider ref="./db.state.current_tx" value={$ctx.begin_tx} />

        <Call fn="maybe_fail" />

        <Return value={$ctx.maybe_fail} />
    </If>

    <Call module="void_mod" in={601} />

    <Call fn="use" />

    <Return value={$ctx.use} />
</Module>
`
        })

        runCommand(
            ref_host_gen,
            [
                gen,
                'begin_tx.zx',
                'read_scoped.zx',
                'maybe_fail.zx',
                'touch_work.zx',
                'sub_read.rx',
                'sc_basic.rx',
                'void_mod.rx'
            ],
            project
        )

        writeProjectFiles(gen, {
            'db.zig': `const std = @import("std");
const abi = @import("zxc_abi");

pub const Slot = struct {
    id: u64 = 0,
    closed: bool = false,
};

const SpinLock = struct {
    state: u32 = 0,
    pub fn lock(self: *SpinLock) void {
        while (@cmpxchgWeak(u32, &self.state, 0, 1, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }
    pub fn unlock(self: *SpinLock) void {
        @atomicStore(u32, &self.state, 0, .release);
    }
};

var mutex: SpinLock = .{};
var slots: [128]Slot = undefined;
var slot_cursor: usize = 0;
pub var open_count: u64 = 0;
pub var close_count: u64 = 0;
pub var closed_ids: [128]u64 = undefined;
pub var auto_seq: u64 = 900;

pub fn reset() void {
    mutex.lock();
    defer mutex.unlock();
    open_count = 0;
    close_count = 0;
}

fn allocHandle(id: u64) *Slot {
    mutex.lock();
    defer mutex.unlock();
    const idx = slot_cursor;
    slot_cursor += 1;
    slots[idx] = .{ .id = id, .closed = false };
    open_count += 1;
    return &slots[idx];
}

fn freeHandle(slot: *Slot) void {
    mutex.lock();
    defer mutex.unlock();
    if (slot.closed) @panic("SR-2b double close detected!");
    slot.closed = true;
    closed_ids[@intCast(close_count)] = slot.id;
    close_count += 1;
}

pub fn openStream(id: u64) abi.native.@"zig:db".Stream {
    return @ptrCast(allocHandle(id));
}

pub fn nextAutoStream() abi.native.@"zig:db".Stream {
    mutex.lock();
    auto_seq += 1;
    const id = auto_seq;
    mutex.unlock();
    return openStream(id);
}

pub fn closeStream(raw: abi.native.@"zig:db".Stream) void {
    freeHandle(@ptrCast(@alignCast(raw)));
}

pub fn readStream(raw: abi.native.@"zig:db".Stream) u64 {
    const slot: *const Slot = @ptrCast(@alignCast(raw));
    if (slot.closed) @panic("SR-2b use-after-close detected!");
    return slot.id;
}

pub fn failOnStream(raw: abi.native.@"zig:db".Stream) error{Boom}!u64 {
    _ = readStream(raw);
    return error.Boom;
}

pub fn activeCount() u64 {
    mutex.lock();
    defer mutex.unlock();
    return open_count - close_count;
}

pub fn openPool(id: u64) abi.native.@"zig:db".Pool {
    return @ptrCast(allocHandle(id));
}

pub fn closePool(raw: abi.native.@"zig:db".Pool) void {
    freeHandle(@ptrCast(@alignCast(raw)));
}

pub fn readPool(raw: abi.native.@"zig:db".Pool, add: u64) u64 {
    const slot: *const Slot = @ptrCast(@alignCast(raw));
    if (slot.closed) @panic("SR-2b pool use-after-close detected!");
    return slot.id + add;
}
`,
            'sr2b_runtime_test.zig': `const std = @import("std");
const app = @import("application");
const db = @import("db");

fn execCase(allocator: std.mem.Allocator, mode: u64) !u64 {
    return app.executeIn(allocator, mode);
}

test "SR-2b runtime self-closing <Provider ref> applies across calls and disposes LIFO at block exit and before Else" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const alloc = arena.allocator();

    // 1. Self-closing <Provider ref> in helper module applies across calls and disposes LIFO on return
    db.reset();
    try std.testing.expectEqual(@as(u64, 14010), try execCase(alloc, 1));
    try std.testing.expectEqual(@as(u64, 2), db.open_count);
    try std.testing.expectEqual(@as(u64, 2), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{ 400, 300 }, db.closed_ids[0..2]);

    // 2. Self-closing <Provider ref> inside <If> with <Else> closes immediately at branch exit before post-<If> call
    db.reset();
    try std.testing.expectEqual(@as(u64, 0), try execCase(alloc, 2));
    try std.testing.expectEqual(@as(u64, 1), db.open_count);
    try std.testing.expectEqual(@as(u64, 1), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{501}, db.closed_ids[0..1]);

    // 3. Early <Return> under two self-closing <Provider ref> unwinds in reverse LIFO order [402, 302]
    db.reset();
    try std.testing.expectEqual(@as(u64, 704), try execCase(alloc, 3));
    try std.testing.expectEqual(@as(u64, 2), db.open_count);
    try std.testing.expectEqual(@as(u64, 2), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{ 402, 302 }, db.closed_ids[0..2]);

    // 4. Mid-block throw under two self-closing <Provider ref> unwinds in reverse LIFO order [403, 303]
    db.reset();
    try std.testing.expectError(error.Boom, execCase(alloc, 4));
    try std.testing.expectEqual(@as(u64, 2), db.open_count);
    try std.testing.expectEqual(@as(u64, 2), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{ 403, 303 }, db.closed_ids[0..2]);

    // 5. Self-closing <Provider ref> inside a void module with no <Return> closes before caller continues
    db.reset();
    try std.testing.expectEqual(@as(u64, 0), try execCase(alloc, 5));
    try std.testing.expectEqual(@as(u64, 1), db.open_count);
    try std.testing.expectEqual(@as(u64, 1), db.close_count);
    try std.testing.expectEqualSlices(u64, &.{601}, db.closed_ids[0..1]);
}
`
        })

        const manifest_lines = readFileSync(join(gen, 'manifest.tsv'), 'utf8')
            .trim()
            .split('\n')
            .filter(Boolean)
            .map(l => l.split('\t'))

        const mods: string[] = []
        const mod_deps = new Map<string, string[]>()
        for (const [owner, target] of manifest_lines) {
            if (owner === 'mod') {
                mods.push(target)
            } else {
                const list = mod_deps.get(owner) ?? []
                list.push(target)
                mod_deps.set(owner, list)
            }
        }

        const args = ['test', '-OReleaseSmall', '--dep', 'application', '--dep', 'db', '-Mroot=sr2b_runtime_test.zig']
        for (const m of mods) {
            args.push('--dep', 'zxc_abi')
            for (const d of mod_deps.get(m) ?? []) args.push('--dep', d)
            args.push(`-M${m}=${m}.zig`)
        }
        args.push('--dep', 'zxc_abi')
        for (const d of mod_deps.get('entry') ?? []) args.push('--dep', d)
        args.push('-Mapplication=application.zig', '-Mzxc_abi=types.zig')
        args.push('--dep', 'zxc_abi', '-Mdb=db.zig')

        runCommand(zig_exe, args, gen)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('SR-3 runtime SCRUB+GUARD 25-iteration zero-leak and FailingAllocator OOM unwind E2E', () => {
    if (!zig_exe || !ref_host_gen) return

    const directory = mkdtempSync(join(tmpdir(), 'zxc-sr3-runtime-'))
    const project = join(directory, 'project')
    const gen = join(directory, 'gen')

    try {
        mkdirSync(project)
        mkdirSync(gen)

        writeProjectFiles(project, {
            'db.d.zx': `export enum Error {
    Boom
}

export declare ref Stream {
    ownership: owned,
    dispose: closeStream,
    sync: false
}

export declare ref Pool {
    ownership: owned,
    dispose: closePool,
    sync: true
}

export declare function openStream(id: u64): Stream
export declare function nextAutoStream(): Stream
export declare function closeStream(s: Stream): void
export declare function readStream(s: Stream): u64
export declare function failOnStream(s: Stream): u64 throws { Boom }
export declare function activeCount(): u64
export declare function openPool(id: u64): Pool
export declare function closePool(p: Pool): void
export declare function readPool(p: Pool, add: u64): u64 concurrent
`,
            'ui.d.zx': `export declare ref Window {
    ownership: borrowed
}

export declare function winMagic(w: Window): u64
`,
            'db.state.zx': `import { createRef, createState } from "std:state"
import {
    closePool,
    closeStream,
    nextAutoStream,
    openPool,
    openStream
} from "zig:db"

import type { Pool, Stream } from "zig:db"

export const counter = createState({
    name: "counter",
    initialState: { runs: 0 }
})

export const current_tx = createRef<Stream>({
    dispose: closeStream
})

export const work_dir = createRef({
    init: (id: u64) => openStream(id),
    dispose: closeStream
})

export const shared_pool = createRef({
    init: (id: u64) => openPool(id),
    dispose: closePool
})

export const auto_stream = createRef({
    init: () => nextAutoStream(),
    dispose: closeStream
})
`,
            'begin_tx.zx': `import { openStream } from "zig:db"

import type { Stream } from "zig:db"

export type Input = u64

export type Output = Stream

export default function (in: Input): Output {
    return openStream(in)
}
`,
            'read_scoped.zx': `import { useRef } from "std:state"
import { readStream } from "zig:db"

import { current_tx, work_dir } from "./db.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const tx = useRef(current_tx)
    const dir = useRef(work_dir)

    return in + readStream(tx.current) + readStream(dir.current)
}
`,
            'maybe_fail.zx': `import { useRef } from "std:state"
import { failOnStream } from "zig:db"

import { work_dir } from "./db.state"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    const dir = useRef(work_dir)

    return try! failOnStream(dir.current)
}
`,
            'use.zx': `import { activeCount } from "zig:db"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    return activeCount()
}
`,
            'read_auto.zx': `import { useRef } from "std:state"
import { readStream } from "zig:db"

import { auto_stream } from "./db.state"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    const s = useRef(auto_stream)

    return readStream(s.current)
}
`,
            'read_work_and_pool.zx': `import { useRef } from "std:state"
import { readPool, readStream } from "zig:db"

import { shared_pool, work_dir } from "./db.state"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    const d = useRef(work_dir)
    const p = useRef(shared_pool)

    return readPool(p.current, readStream(d.current))
}
`,
            'alloc_work.zx': `import { useRef } from "std:state"
import { readStream } from "zig:db"

import { current_tx, work_dir } from "./db.state"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const tx = useRef(current_tx)
    const dir = useRef(work_dir)
    const base: u64 = readStream(tx.current) + readStream(dir.current)
    const buf: u64[] = [base, in, base + in, base * 2]
    const extra = buf.push(base + 1).value
    const doubled = extra.map(x => x + 1).value

    return doubled[0] + doubled[doubled.length - 1]
}
`,
            'sub_read.rx': `<Module>
    <Args in={u64} out={u64} />

    <Call fn="read_scoped" in={$in} />

    <Return value={$ctx.read_scoped} />
</Module>
`,
            'sc_basic.rx': `<Module>
    <Args in={u64} out={u64} />

    <Provider ref="./db.state.work_dir" args={300} />

    <Call fn="begin_tx" in={400} />

    <Provider ref="./db.state.current_tx" value={$ctx.begin_tx} />

    <Call module="sub_read" in={$in} />

    <Call fn="read_scoped" in={$ctx.sub_read} />

    <Return value={$ctx.read_scoped} />
</Module>
`,
            'main.rx': `<Module>
    <Args in={u64} out={u64} />
    <State from="db" as="s" />

    <If on={$in == 1}>
        <Call fn="begin_tx" in={100} />

        <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
            <Provider ref="./db.state.work_dir" args={200}>
                <Call module="sub_read" in={5} />
            </Provider>
        </Provider>

        <Call fn="use" />

        <Return value={$ctx.sub_read * 10 + $ctx.use} />
    </If>

    <If on={$in == 2}>
        <Call module="sc_basic" in={1} />

        <Call fn="use" />

        <Return value={$ctx.sc_basic * 10 + $ctx.use} />
    </If>

    <If on={$in == 3}>
        <Call fn="begin_tx" in={102} />

        <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
            <Provider ref="./db.state.work_dir" args={202}>
                <Call module="sub_read" in={0} />

                <If on={$in == 3}>
                    <Return value={$ctx.sub_read} />
                </If>
            </Provider>
        </Provider>

        <Return value={0} />
    </If>

    <If on={$in == 4}>
        <Call fn="begin_tx" in={103} />

        <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
            <Provider ref="./db.state.work_dir" args={203}>
                <Call fn="maybe_fail" />
            </Provider>
        </Provider>

        <Return value={$ctx.maybe_fail} />
    </If>

    <If on={$in == 5}>
        <Task name="before_shadow" out={$ctx.read_auto}>
            <Call fn="read_auto" />
        </Task>

        <Task name="during_shadow" out={$ctx.read_auto}>
            <Provider ref="./db.state.auto_stream">
                <Call fn="read_auto" />
            </Provider>
        </Task>

        <Call fn="read_auto" />

        <Return value={$ctx.task.before_shadow * 1000000 + $ctx.task.during_shadow * 1000 + $ctx.read_auto} />
    </If>

    <If on={$in == 7}>
        <Call fn="begin_tx" in={801} />

        <Provider ref="./db.state.current_tx" value={$ctx.begin_tx}>
            <Provider ref="./db.state.work_dir" args={802}>
                <Call fn="alloc_work" in={$in} />
            </Provider>
        </Provider>

        <Call fn="use" />

        <Return value={$ctx.alloc_work * 10 + $ctx.use} />
    </If>

    <Provider ref="./db.state.shared_pool" args={500}>
        <Parallel>
            <Task name="t1">
                <Provider ref="./db.state.work_dir" args={701}>
                    <Call fn="read_work_and_pool" />

                    <Return value={$ctx.read_work_and_pool} />
                </Provider>
            </Task>

            <Task name="t2">
                <Provider ref="./db.state.work_dir" args={702}>
                    <Call fn="read_work_and_pool" />

                    <Return value={$ctx.read_work_and_pool} />
                </Provider>
            </Task>
        </Parallel>
    </Provider>

    <Call fn="use" />

    <Return value={($ctx.task.t1 + $ctx.task.t2) * 10 + $ctx.use} />
</Module>
`
        })

        runCommand(
            ref_host_gen,
            [
                gen,
                'begin_tx.zx',
                'read_scoped.zx',
                'maybe_fail.zx',
                'read_auto.zx',
                'read_work_and_pool.zx',
                'alloc_work.zx',
                'sub_read.rx',
                'sc_basic.rx'
            ],
            project
        )

        writeProjectFiles(gen, {
            'db.zig': `const std = @import("std");
const abi = @import("zxc_abi");

pub const Slot = struct {
    id: u64 = 0,
    closed: bool = false,
};

const SpinLock = struct {
    state: u32 = 0,
    pub fn lock(self: *SpinLock) void {
        while (@cmpxchgWeak(u32, &self.state, 0, 1, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }
    pub fn unlock(self: *SpinLock) void {
        @atomicStore(u32, &self.state, 0, .release);
    }
};

var mutex: SpinLock = .{};
var slots: [2048]Slot = undefined;
var slot_cursor: usize = 0;
pub var open_count: u64 = 0;
pub var close_count: u64 = 0;
pub var closed_ids: [2048]u64 = undefined;
pub var auto_seq: u64 = 900;

pub fn reset() void {
    mutex.lock();
    defer mutex.unlock();
    open_count = 0;
    close_count = 0;
}

fn allocHandle(id: u64) *Slot {
    mutex.lock();
    defer mutex.unlock();
    const idx = slot_cursor;
    slot_cursor += 1;
    slots[idx] = .{ .id = id, .closed = false };
    open_count += 1;
    return &slots[idx];
}

fn freeHandle(slot: *Slot) void {
    mutex.lock();
    defer mutex.unlock();
    if (slot.closed) @panic("SR-3 double close detected!");
    slot.closed = true;
    closed_ids[@intCast(close_count)] = slot.id;
    close_count += 1;
}

pub fn openStream(id: u64) abi.native.@"zig:db".Stream {
    return @ptrCast(allocHandle(id));
}

pub fn nextAutoStream() abi.native.@"zig:db".Stream {
    mutex.lock();
    auto_seq += 1;
    const id = auto_seq;
    mutex.unlock();
    return openStream(id);
}

pub fn closeStream(raw: abi.native.@"zig:db".Stream) void {
    freeHandle(@ptrCast(@alignCast(raw)));
}

pub fn readStream(raw: abi.native.@"zig:db".Stream) u64 {
    const slot: *const Slot = @ptrCast(@alignCast(raw));
    if (slot.closed) @panic("SR-3 use-after-close detected!");
    return slot.id;
}

pub fn failOnStream(raw: abi.native.@"zig:db".Stream) error{Boom}!u64 {
    _ = readStream(raw);
    return error.Boom;
}

pub fn activeCount() u64 {
    mutex.lock();
    defer mutex.unlock();
    return open_count - close_count;
}

pub fn openPool(id: u64) abi.native.@"zig:db".Pool {
    return @ptrCast(allocHandle(id));
}

pub fn closePool(raw: abi.native.@"zig:db".Pool) void {
    freeHandle(@ptrCast(@alignCast(raw)));
}

pub fn readPool(raw: abi.native.@"zig:db".Pool, add: u64) u64 {
    const slot: *const Slot = @ptrCast(@alignCast(raw));
    if (slot.closed) @panic("SR-3 pool use-after-close detected!");
    return slot.id + add;
}
`,
            'sr3_runtime_test.zig': `const std = @import("std");
const State = @import("zxc_state");
const db = @import("db");

fn execCase(state: *State, mode: u64) !u64 {
    var req = state.request();
    defer req.deinit();
    return req.execute(mode);
}

test "SR-3 runtime SCRUB+GUARD 25-iteration zero-leak and FailingAllocator OOM unwind" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    {
        var state = State{ .arena = &arena };
        defer state.deinit();
        try state.initialize();

        for (0..25) |iter| {
            // 1. Wrapping nested <Provider ref>
            db.reset();
            try std.testing.expectEqual(@as(u64, 3050), try execCase(&state, 1));
            try std.testing.expectEqual(@as(u64, 2), db.open_count);
            try std.testing.expectEqual(@as(u64, 2), db.close_count);
            try std.testing.expectEqualSlices(u64, &.{ 200, 100 }, db.closed_ids[0..2]);

            // 2. Self-closing <Provider ref>
            db.reset();
            try std.testing.expectEqual(@as(u64, 14010), try execCase(&state, 2));
            try std.testing.expectEqual(@as(u64, 2), db.open_count);
            try std.testing.expectEqual(@as(u64, 2), db.close_count);
            try std.testing.expectEqualSlices(u64, &.{ 400, 300 }, db.closed_ids[0..2]);

            // 3. Early <Return> inside nested <Provider ref>
            db.reset();
            try std.testing.expectEqual(@as(u64, 304), try execCase(&state, 3));
            try std.testing.expectEqual(@as(u64, 2), db.open_count);
            try std.testing.expectEqual(@as(u64, 2), db.close_count);
            try std.testing.expectEqualSlices(u64, &.{ 202, 102 }, db.closed_ids[0..2]);

            // 4. Mid-block throw inside nested <Provider ref>
            db.reset();
            try std.testing.expectError(error.Boom, execCase(&state, 4));
            try std.testing.expectEqual(@as(u64, 2), db.open_count);
            try std.testing.expectEqual(@as(u64, 2), db.close_count);
            try std.testing.expectEqualSlices(u64, &.{ 203, 103 }, db.closed_ids[0..2]);

            // 5. Local shadowing of global auto_stream (901 initialized once on iter 0)
            db.reset();
            const shadow_id: u64 = 902 + iter;
            const expected_shadow: u64 = 901_000_000 + shadow_id * 1000 + 901;
            try std.testing.expectEqual(expected_shadow, try execCase(&state, 5));
            const expected_opens: u64 = if (iter == 0) 2 else 1;
            try std.testing.expectEqual(expected_opens, db.open_count);
            try std.testing.expectEqual(@as(u64, 1), db.close_count);
            try std.testing.expectEqualSlices(u64, &.{shadow_id}, db.closed_ids[0..1]);

            // 6. <Parallel> outer sync: true + per-branch isolated sync: false
            db.reset();
            try std.testing.expectEqual(@as(u64, 24030), try execCase(&state, 6));
            try std.testing.expectEqual(@as(u64, 3), db.open_count);
            try std.testing.expectEqual(@as(u64, 3), db.close_count);
            try std.testing.expectEqual(@as(u64, 500), db.closed_ids[2]);
            try std.testing.expect(
                (db.closed_ids[0] == 701 and db.closed_ids[1] == 702) or
                    (db.closed_ids[0] == 702 and db.closed_ids[1] == 701),
            );
        }
    }

    // After state.deinit(), global singleton 901 is disposed exactly once.
    try std.testing.expectEqual(@as(u64, 4), db.close_count);
    try std.testing.expectEqual(@as(u64, 901), db.closed_ids[3]);

    // std.testing.FailingAllocator OOM unwind sweep across every allocation point until completion.
    var saw_success = false;
    var fail_idx: usize = 0;
    while (fail_idx <= 64) : (fail_idx += 1) {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = fail_idx });
        var oom_arena = std.heap.ArenaAllocator.init(failing.allocator());
        defer oom_arena.deinit();

        var oom_state = State{ .arena = &oom_arena };
        defer oom_state.deinit();

        oom_state.initialize() catch |err| {
            try std.testing.expectEqual(error.OutOfMemory, err);
            continue;
        };

        db.reset();
        const res = execCase(&oom_state, 7) catch |err| {
            try std.testing.expectEqual(error.OutOfMemory, err);
            try std.testing.expectEqual(db.open_count, db.close_count);
            continue;
        };

        try std.testing.expectEqual(@as(u64, 32090), res);
        try std.testing.expectEqual(@as(u64, 2), db.open_count);
        try std.testing.expectEqual(@as(u64, 2), db.close_count);
        try std.testing.expectEqualSlices(u64, &.{ 802, 801 }, db.closed_ids[0..2]);
        saw_success = true;
        break;
    }

    try std.testing.expect(saw_success);
}
`
        })

        const manifest_lines = readFileSync(join(gen, 'manifest.tsv'), 'utf8')
            .trim()
            .split('\n')
            .filter(Boolean)
            .map(l => l.split('\t'))

        const mods: string[] = []
        const mod_deps = new Map<string, string[]>()
        for (const [owner, target] of manifest_lines) {
            if (owner === 'mod') {
                mods.push(target)
            } else {
                const list = mod_deps.get(owner) ?? []
                list.push(target)
                mod_deps.set(owner, list)
            }
        }

        const args = ['test', '-ODebug', '--dep', 'zxc_state', '--dep', 'db', '-Mroot=sr3_runtime_test.zig']
        for (const m of mods) {
            args.push('--dep', 'zxc_abi')
            for (const d of mod_deps.get(m) ?? []) args.push('--dep', d)
            args.push(`-M${m}=${m}.zig`)
        }
        args.push('--dep', 'zxc_abi')
        for (const d of mod_deps.get('entry') ?? []) args.push('--dep', d)
        args.push('-Mapplication=application.zig', '-Mzxc_abi=types.zig')
        args.push('--dep', 'zxc_abi', '-Mdb=db.zig')

        runCommand(zig_exe, args, gen)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})

test('DX-126: createState<Deque<T>> root and nested struct support mut indexed list writes', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-dx126-deque-'))
    const project = join(directory, 'project')
    const addon_path = join(directory, 'app.node')

    try {
        mkdirSync(project)

        writeProjectFiles(project, {
            'deque/model.zx': `export type Deque<T> = { items: T?[], head: u64, count: u64 }
`,
            'deque/empty.zx': `import type { Deque } from "./model"

export default function empty<T>(): Deque<T> {
    return { items: [], head: 0, count: 0 }
}
`,
            'deque/ensure_capacity.zx': `import type { Deque } from "./model"

export default function ensureCapacity<T>(mut dq: Deque<T>): void {
    const empty_item: T? = null

    if (dq.items.is_empty) {
        const buf: T?[] = Array.filled(8, empty_item)

        dq.items = buf
        dq.head = 0

        return
    }

    const old_cap = dq.items.length

    if (dq.count < old_cap) {
        return
    }

    const old_mask = old_cap - 1
    const new_cap = old_cap * 2
    const head = dq.head
    const count = dq.count
    const old_items = dq.items
    const next_items: T?[] = Array.filled(new_cap, empty_item)

    dq.items = loop({ i: 0, buf: next_items }, {
        while: s => s.i < count,
        next: s => {
            s.buf[s.i] = old_items[(head + s.i) & old_mask]
            s.i += 1
        },
        return: s => s.buf
    })

    dq.head = 0
}
`,
            'deque/push_back.zx': `import ensureCapacity from "./ensure_capacity"

import type { Deque } from "./model"

export default function pushBack<T>(mut dq: Deque<T>, item: T): void {
    ensureCapacity(dq)

    const mask = dq.items.length - 1
    const tail_idx = (dq.head + dq.count) & mask

    dq.items[tail_idx] = item
    dq.count += 1
}
`,
            'deque/push_front.zx': `import ensureCapacity from "./ensure_capacity"

import type { Deque } from "./model"

export default function pushFront<T>(mut dq: Deque<T>, item: T): void {
    ensureCapacity(dq)

    const mask = dq.items.length - 1
    const new_head = (dq.head -% 1) & mask

    dq.items[new_head] = item
    dq.head = new_head
    dq.count += 1
}
`,
            'deque/pop_front.zx': `import type { Deque } from "./model"

export default function popFront<T>(mut dq: Deque<T>): T? {
    if (dq.count.is_zero) {
        return null
    }

    const head = dq.head
    const mask = dq.items.length - 1
    const val = dq.items[head]

    dq.items[head] = null
    dq.head = (head + 1) & mask
    dq.count -= 1

    return val
}
`,
            'deque/clear.zx': `import type { Deque } from "./model"

export default function clear<T>(mut dq: Deque<T>): void {
    if (dq.count.is_zero) {
        dq.head = 0

        return
    }

    const mask = dq.items.length - 1
    const head = dq.head
    const count = dq.count

    loop({ i: 0 }, {
        while: s => s.i < count,
        next: s => {
            dq.items[(head + s.i) & mask] = null
            s.i += 1
        }
    })

    dq.head = 0
    dq.count = 0
}
`,
            'deque/index.zx': `export { default as clear } from "./clear"
export { default as empty } from "./empty"
export { default as popFront } from "./pop_front"
export { default as pushBack } from "./push_back"
export { default as pushFront } from "./push_front"

export type { Deque } from "./model"
`,
            'states.state.zx': `import { createState } from "std:state"

import type { Deque } from "./deque"

export type QueueEntry = { id: u64, weight: u64 }

export type WrappedQueue = { q: Deque<QueueEntry>, processed: u64 }

export const directQueue = createState<Deque<QueueEntry>>({
    name: "direct_q",
    initialState: { items: [], head: 0, count: 0 }
})

export const wrappedQueue = createState<WrappedQueue>({
    name: "wrapped_q",
    initialState: { q: { items: [], head: 0, count: 0 }, processed: 0 }
})
`,
            'handler.zx': `import { useState } from "std:state"

import { clear, popFront, pushBack, pushFront } from "./deque"
import { directQueue, wrappedQueue } from "./states.state"

import type { Deque } from "./deque"
import type { QueueEntry } from "./states.state"

export type Input = {
    mode: u64,
    count: u64,
    pop_n: u64,
    base: u64
}

export type Output = {
    direct_popped: u64,
    direct_rem: u64,
    wrapped_popped: u64,
    wrapped_rem: u64,
    processed: u64
}

export type StepOut = { weight_sum: u64, popped_count: u64 }

export default function (in: Input): Output {
    const [direct_snap, set_direct] = useState(directQueue)
    const [wrapped_snap, set_wrapped] = useState(wrappedQueue)

    const next_q = copy(direct_snap)

    mut q = next_q

    const d_res = runStep(q, in)
    const direct_rem = next_q.count

    set_direct(next_q)

    const next_w = copy(wrapped_snap)

    mut w = next_w

    const w_res = runStep(w.q, in)

    w.processed += w_res.popped_count

    const wrapped_rem = next_w.q.count
    const processed = next_w.processed

    set_wrapped(next_w)

    return {
        direct_popped: d_res.weight_sum,
        direct_rem,
        wrapped_popped: w_res.weight_sum,
        wrapped_rem,
        processed
    }
}

function runStep(mut dq: Deque<QueueEntry>, req: Input): StepOut {
    if (req.mode == 0) {
        loop({ i: 0 }, {
            while: s => s.i < req.count,
            next: s => {
                const id = req.base + s.i

                pushBack(dq, { id, weight: id * 10 })
                s.i += 1
            }
        })

        return { weight_sum: 0, popped_count: 0 }
    }

    if (req.mode == 1) {
        loop({ i: 0 }, {
            while: s => s.i < req.count,
            next: s => {
                const id = req.base + s.i

                pushFront(dq, { id, weight: id * 100 })
                s.i += 1
            }
        })

        return popMany(dq, req.pop_n)
    }

    const popped = popMany(dq, req.pop_n)

    clear(dq)

    loop({ i: 0 }, {
        while: s => s.i < req.count,
        next: s => {
            const id = req.base + s.i + 1

            pushBack(dq, { id, weight: id * 10 })
            s.i += 1
        }
    })

    return popped
}

function popMany(mut dq: Deque<QueueEntry>, count: u64): StepOut {
    return loop({ i: 0, weight_sum: 0, popped_count: 0 }, {
        while: s => s.i < count,
        next: s => {
            const item = popFront(dq)

            if (item.is_not_null) {
                s.weight_sum += item.weight
                s.popped_count += 1
            }

            s.i += 1
        },
        return: s => s.pick("weight_sum", "popped_count")
    })
}
`,
            'main.rx': `<Module>
    <Type from="handler" as="Handler" />

    <Args in={Handler.Input} out={Handler.Output} />

    <State from="states" as="s" />

    <Call fn="handler" in={$in} />

    <Return value={$ctx.handler} />
</Module>
`
        })

        runCommand(compiler, ['build', 'main.rx', '--host', 'node', '--out', addon_path], project)

        const loaded = require(addon_path) as {
            execute: (input: { mode: bigint; count: bigint; pop_n: bigint; base: bigint }) => {
                direct_popped: bigint
                direct_rem: bigint
                wrapped_popped: bigint
                wrapped_rem: bigint
                processed: bigint
            }
        }

        assert.deepEqual(loaded.execute({ mode: 0n, count: 12n, pop_n: 0n, base: 1n }), {
            direct_popped: 0n,
            direct_rem: 12n,
            wrapped_popped: 0n,
            wrapped_rem: 12n,
            processed: 0n
        })

        assert.deepEqual(loaded.execute({ mode: 1n, count: 3n, pop_n: 5n, base: 100n }), {
            direct_popped: 30330n,
            direct_rem: 10n,
            wrapped_popped: 30330n,
            wrapped_rem: 10n,
            processed: 5n
        })

        assert.deepEqual(loaded.execute({ mode: 0n, count: 8n, pop_n: 0n, base: 20n }), {
            direct_popped: 0n,
            direct_rem: 18n,
            wrapped_popped: 0n,
            wrapped_rem: 18n,
            processed: 5n
        })

        assert.deepEqual(loaded.execute({ mode: 2n, count: 2n, pop_n: 3n, base: 500n }), {
            direct_popped: 120n,
            direct_rem: 2n,
            wrapped_popped: 120n,
            wrapped_rem: 2n,
            processed: 8n
        })

        assert.deepEqual(loaded.execute({ mode: 1n, count: 1n, pop_n: 3n, base: 700n }), {
            direct_popped: 80030n,
            direct_rem: 0n,
            wrapped_popped: 80030n,
            wrapped_rem: 0n,
            processed: 11n
        })
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})
