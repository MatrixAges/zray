import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { basename, dirname, join, resolve } from 'node:path'
import { test } from 'node:test'

type TestEntryReport = {
    entry: string
    tier: string
    cacheable: boolean
    cache_key: string
    transitive_ir_digest: string
    provider_bindings_digest: string
    capabilities: Array<string>
    has_os: boolean
    has_state: boolean
    has_ffi: boolean
    status: string
    exit_code: number
    duration_ms: number
    diagnostic: string
}

type SkippedEntryReport = {
    entry: string
    reason: string
}

type TestSummary = {
    total: number
    selected: number
    skipped: number
    passed: number
    cached: number
    failed: number
}

type TestRunReport = {
    ok: boolean
    root: string
    compiler_digest: string
    target: string
    optimize: string
    classify_only: boolean
    selected: Array<TestEntryReport>
    skipped: Array<SkippedEntryReport>
    summary: TestSummary
}

const compiler = resolve(process.argv[2])
const base_dir = resolve(process.argv[3])

function prepareWorkspace(name: string): { workspace: string; cache_dir: string } {
    const workspace = join(base_dir, name)
    const cache_dir = join(base_dir, `${name}_cache`)

    rmSync(workspace, { recursive: true, force: true })
    rmSync(cache_dir, { recursive: true, force: true })
    mkdirSync(workspace, { recursive: true })
    mkdirSync(cache_dir, { recursive: true })

    return { workspace, cache_dir }
}

function writeFiles(root: string, files: Record<string, string>) {
    for (const [rel_path, content] of Object.entries(files)) {
        const target = join(root, rel_path)

        mkdirSync(dirname(target), { recursive: true })
        writeFileSync(target, content)
    }
}

function runZxcTest(args: { cwd: string; cli_args: Array<string>; allow_failure?: boolean }): {
    status: number
    report: TestRunReport
} {
    const { cwd, cli_args, allow_failure } = args

    const result = spawnSync(compiler, ['test', ...cli_args], {
        cwd,
        env: { ...process.env, ZXC_RESIDENT_GENERATOR: '0' },
        encoding: 'utf8',
        timeout: 180_000
    })

    assert.ifError(result.error)
    assert.equal(result.signal, null, result.stderr + result.stdout)

    const exit_status = result.status ?? -1

    if (!allow_failure) {
        assert.equal(exit_status, 0, result.stderr + result.stdout)
    }

    const raw_json = result.stdout.trim()

    assert.notEqual(raw_json, '', `Expected JSON stdout, stderr was: ${result.stderr}`)

    return {
        status: exit_status,
        report: JSON.parse(raw_json) as TestRunReport
    }
}

function matchesEntry(entry: string, name: string): boolean {
    return (
        entry === name ||
        entry === `./${name}` ||
        entry.endsWith(`/${name}`) ||
        entry.endsWith(`\\${name}`) ||
        basename(entry) === name
    )
}

function requireEntry(entries: Array<TestEntryReport>, name: string): TestEntryReport {
    const found = entries.find(item => matchesEntry(item.entry, name))

    assert.ok(found, `Missing entry ${name} in: ${entries.map(item => item.entry).join(', ')}`)

    return found
}

function requireSkipped(entries: Array<SkippedEntryReport>, name: string): SkippedEntryReport {
    const found = entries.find(item => matchesEntry(item.entry, name))

    assert.ok(found, `Missing skipped entry ${name} in: ${entries.map(item => item.entry).join(', ')}`)

    return found
}

function pureModuleSource(addend: number, extra_ws = ''): string {
    return `import { blake3 } from "std:crypto/blake3"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    ${extra_ws}const digest = blake3("bt9-pure".bytes)
    const base: u64 = 40 + ${addend}

    return base + digest.length
}
`
}

function targetModuleSource(): string {
    return `import os from "std:os"

export type Input = void

export type Output = string

export default function (in: Input): Output {
    return os.platform()
}
`
}

function counterStateSource(): string {
    return `import { createState } from "std:state"

export type Counter = { count: u64 }

export const counter = createState<Counter>({
    name: "counter",
    initialState: { count: 0 },
    reducers: {
        increment: (state, delta: u64) => {
            state.count += delta
        }
    }
})
`
}

function sandboxedModuleSource(): string {
    return `import fs from "std:fs"
import { useState } from "std:state"

import { counter } from "./counter.state"

export type Input = void

export type Output = { text: string, count: u64 }

export default function (in: Input): Output {
    const [val, set_counter] = useState(counter)

    set_counter(s => ({ count: s.count + 1 }))
    fs.writeText({ path: "virtual.txt", text: "sandboxed" })

    const text = fs.readText({ path: "virtual.txt", max_bytes: 64 })

    return { text, count: val.count + 1 }
}
`
}

function hostFsModuleSource(): string {
    return `import fs from "std:fs"
import integers from "std:integer"
import utf from "std:utf"

export type Input = void

export type Output = u32

export default function (in: Input): Output {
    const existing = fs.readFileOptional("counter.txt")
    const current = parseCounter(existing)
    const next = current + 1

    fs.writeText({ path: "counter.txt", text: \`\${next}\` })

    return next
}

function parseCounter(raw: u8[]?): u32 {
    if (raw.is_null) {
        return 0
    }

    return integers.parseDecimalU32(utf.decode(raw).trimmed).or_zero
}
`
}

test('BT-9 Test 1: 5-level TestTier classification (--classify-only --json)', () => {
    const { workspace, cache_dir } = prepareWorkspace('test1_classify')

    writeFiles(workspace, {
        'pure_op.zx': pureModuleSource(2),
        'pure_test.rx': '<Module fn="./pure_op" />\n',
        'target_op.zx': targetModuleSource(),
        'target_test.rx': '<Module fn="./target_op" />\n',
        'counter.state.zx': counterStateSource(),
        'sandboxed_op.zx': sandboxedModuleSource(),
        'sandboxed_test.rx': `<Module>
    <Provider capability="fs" with="std:test/fs" />
    <State from="counter" as="counter" />

    <Call fn="sandboxed_op" in={$in} />

    <Return value={$ctx.sandboxed_op} />
</Module>
`,
        'host_fs_op.zx': hostFsModuleSource(),
        'host_fs_test.rx': '<Module fn="./host_fs_op" />\n',
        'partial_op.zx': `import fs from "std:fs"
import time from "std:time"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    fs.writeText({ path: "partial.txt", text: "ok" })

    return time.monotonicNs()
}
`,
        'partial_provider_test.rx': `<Module>
    <Provider capability="fs" with="std:test/fs" />

    <Call fn="partial_op" in={$in} />

    <Return value={$ctx.partial_op} />
</Module>
`,
        'ping.zx': `export type Input = void

export type Output = string

export default function (in: Input): Output {
    return "pong"
}
`,
        'ping.rx': '<Module fn="./ping" />\n',
        'gateway_test.gateway.rx': `<Gateway name="gateway_test" listen="127.0.0.1:0">
    <Route method="GET" path="/ping" service="ping" />
</Gateway>
`
    })

    const { report } = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--classify-only', '--cache-dir', cache_dir, '--json']
    })

    assert.equal(report.ok, true)
    assert.equal(report.classify_only, true)
    assert.match(report.compiler_digest, /^[0-9a-f]{64}$/)

    const pure_entry = requireEntry(report.selected, 'pure_test.rx')

    assert.equal(pure_entry.tier, 'Pure')
    assert.equal(pure_entry.cacheable, true)
    assert.equal(pure_entry.has_os, false)
    assert.equal(pure_entry.has_state, false)
    assert.equal(pure_entry.has_ffi, false)
    assert.equal(pure_entry.status, 'classified')
    assert.match(pure_entry.cache_key, /^[0-9a-f]{64}$/)

    const target_entry = requireEntry(report.selected, 'target_test.rx')

    assert.equal(target_entry.tier, 'TargetPure')
    assert.equal(target_entry.cacheable, true)
    assert.equal(target_entry.has_os, true)
    assert.equal(target_entry.status, 'classified')
    assert.match(target_entry.cache_key, /^[0-9a-f]{64}$/)

    const sandboxed_entry = requireEntry(report.selected, 'sandboxed_test.rx')

    assert.equal(sandboxed_entry.tier, 'Sandboxed')
    assert.equal(sandboxed_entry.cacheable, true)
    assert.equal(sandboxed_entry.has_state, true)
    assert.notEqual(sandboxed_entry.provider_bindings_digest, '')
    assert.equal(sandboxed_entry.status, 'classified')
    assert.match(sandboxed_entry.cache_key, /^[0-9a-f]{64}$/)

    const host_fs_entry = requireEntry(report.selected, 'host_fs_test.rx')

    assert.equal(host_fs_entry.tier, 'HostEffectful')
    assert.equal(host_fs_entry.cacheable, false)
    assert.equal(host_fs_entry.cache_key, '')

    const partial_entry = requireEntry(report.selected, 'partial_provider_test.rx')

    assert.equal(partial_entry.tier, 'HostEffectful')
    assert.equal(partial_entry.cacheable, false)
    assert.equal(partial_entry.cache_key, '')

    const discovered_gateway = report.selected.find(item => matchesEntry(item.entry, 'gateway_test.gateway.rx'))
    const gateway_entry =
        discovered_gateway ??
        requireEntry(
            runZxcTest({
                cwd: workspace,
                cli_args: ['gateway_test.gateway.rx', '--classify-only', '--cache-dir', cache_dir, '--json']
            }).report.selected,
            'gateway_test.gateway.rx'
        )

    assert.equal(gateway_entry.tier, 'Uncacheable')
    assert.equal(gateway_entry.cacheable, false)
    assert.equal(gateway_entry.cache_key, '')
})

test('BT-9 Test 2: verdict cache hit, invalidation, target/optimize bucketing, provider digest & --no-test-cache', () => {
    const { workspace, cache_dir } = prepareWorkspace('test2_cache')
    const counter_file = join(workspace, 'counter.txt')

    writeFiles(workspace, {
        'pure_op.zx': pureModuleSource(2),
        'pure_test.rx': '<Module fn="./pure_op" />\n',
        'target_op.zx': targetModuleSource(),
        'target_test.rx': '<Module fn="./target_op" />\n',
        'counter.state.zx': counterStateSource(),
        'sandboxed_op.zx': sandboxedModuleSource(),
        'sandboxed_test.rx': `<Module>
    <Provider capability="fs" with="std:test/fs" />
    <State from="counter" as="counter" />

    <Call fn="sandboxed_op" in={$in} />

    <Return value={$ctx.sandboxed_op} />
</Module>
`,
        'alt_write_text.zx': `export type Input = { path: string, text: string }

export type Output = void

export default function (in: Input): Output {}
`,
        'alt_read_text.zx': `export type Input = { path: string, max_bytes: u64 }

export type Output = string

export default function (in: Input): Output {
    return "alt-sandboxed"
}
`,
        'alt_fs.zx': `export { default as readText } from "./alt_read_text"
export { default as writeText } from "./alt_write_text"
`,
        'host_fs_op.zx': hostFsModuleSource(),
        'host_fs_test.rx': '<Module fn="./host_fs_op" />\n'
    })

    const run_1 = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--cache-dir', cache_dir, '--json']
    })

    assert.equal(run_1.report.ok, true)
    assert.equal(requireEntry(run_1.report.selected, 'pure_test.rx').status, 'pass')
    assert.equal(requireEntry(run_1.report.selected, 'target_test.rx').status, 'pass')
    assert.equal(requireEntry(run_1.report.selected, 'sandboxed_test.rx').status, 'pass')
    assert.equal(requireEntry(run_1.report.selected, 'host_fs_test.rx').status, 'pass')
    assert.equal(readFileSync(counter_file, 'utf8'), '1')

    const initial_pure_digest = requireEntry(run_1.report.selected, 'pure_test.rx').transitive_ir_digest
    const initial_sandboxed = requireEntry(run_1.report.selected, 'sandboxed_test.rx')

    const run_2 = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--cache-dir', cache_dir, '--json']
    })

    assert.equal(run_2.report.ok, true)
    assert.equal(requireEntry(run_2.report.selected, 'pure_test.rx').status, 'cached')
    assert.equal(requireEntry(run_2.report.selected, 'target_test.rx').status, 'cached')
    assert.equal(requireEntry(run_2.report.selected, 'sandboxed_test.rx').status, 'cached')
    assert.equal(requireEntry(run_2.report.selected, 'host_fs_test.rx').status, 'pass')
    assert.equal(readFileSync(counter_file, 'utf8'), '2')

    writeFiles(workspace, {
        'pure_op.zx': pureModuleSource(2, '// whitespace and comment edit\n\n    ')
    })

    const run_3 = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--cache-dir', cache_dir, '--json']
    })

    const pure_after_ws = requireEntry(run_3.report.selected, 'pure_test.rx')

    assert.equal(pure_after_ws.transitive_ir_digest, initial_pure_digest)
    assert.equal(pure_after_ws.status, 'cached')
    assert.equal(readFileSync(counter_file, 'utf8'), '3')

    writeFiles(workspace, {
        'pure_op.zx': pureModuleSource(3)
    })

    const run_4_pass = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--cache-dir', cache_dir, '--json']
    })

    const pure_after_edit = requireEntry(run_4_pass.report.selected, 'pure_test.rx')

    assert.notEqual(pure_after_edit.transitive_ir_digest, initial_pure_digest)
    assert.equal(pure_after_edit.status, 'pass')

    writeFiles(workspace, {
        'pure_op.zx': `export type Input = void

export type Output = u64

export default function (in: Input): Output {
    throw error.IntentionalFailure
}
`
    })

    const run_4_fail_1 = runZxcTest({
        cwd: workspace,
        cli_args: ['pure_test.rx', '--cache-dir', cache_dir, '--json'],
        allow_failure: true
    })

    assert.notEqual(run_4_fail_1.status, 0)
    assert.equal(run_4_fail_1.report.ok, false)
    assert.equal(requireEntry(run_4_fail_1.report.selected, 'pure_test.rx').status, 'fail')

    const run_4_fail_2 = runZxcTest({
        cwd: workspace,
        cli_args: ['pure_test.rx', '--cache-dir', cache_dir, '--json'],
        allow_failure: true
    })

    assert.notEqual(run_4_fail_2.status, 0)
    assert.equal(run_4_fail_2.report.ok, false)
    assert.equal(requireEntry(run_4_fail_2.report.selected, 'pure_test.rx').status, 'fail')

    writeFiles(workspace, {
        'pure_op.zx': pureModuleSource(3)
    })

    const restore_run = runZxcTest({
        cwd: workspace,
        cli_args: ['pure_test.rx', '--cache-dir', cache_dir, '--json']
    })

    assert.equal(restore_run.report.ok, true)

    const native_classify = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--classify-only', '--cache-dir', cache_dir, '--json']
    }).report

    const cross_target = native_classify.target === 'x86_64-linux-musl' ? 'aarch64-macos-none' : 'x86_64-linux-musl'

    const cross_classify = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--classify-only', '--target', cross_target, '--cache-dir', cache_dir, '--json']
    }).report

    assert.equal(
        requireEntry(cross_classify.selected, 'pure_test.rx').cache_key,
        requireEntry(native_classify.selected, 'pure_test.rx').cache_key
    )
    assert.notEqual(
        requireEntry(cross_classify.selected, 'target_test.rx').cache_key,
        requireEntry(native_classify.selected, 'target_test.rx').cache_key
    )
    assert.notEqual(
        requireEntry(cross_classify.selected, 'sandboxed_test.rx').cache_key,
        requireEntry(native_classify.selected, 'sandboxed_test.rx').cache_key
    )

    const safe_classify = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--classify-only', '--optimize', 'safe', '--cache-dir', cache_dir, '--json']
    }).report

    const fast_classify = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--classify-only', '--optimize', 'fast', '--cache-dir', cache_dir, '--json']
    }).report

    for (const name of ['pure_test.rx', 'target_test.rx', 'sandboxed_test.rx']) {
        assert.notEqual(
            requireEntry(fast_classify.selected, name).cache_key,
            requireEntry(safe_classify.selected, name).cache_key,
            `Expected optimize=fast to change cache_key for ${name}`
        )
    }

    writeFiles(workspace, {
        'sandboxed_test.rx': `<Module>
    <Provider capability="fs" with="alt_fs" />
    <State from="counter" as="counter" />

    <Call fn="sandboxed_op" in={$in} />

    <Return value={$ctx.sandboxed_op} />
</Module>
`
    })

    const swap_run = runZxcTest({
        cwd: workspace,
        cli_args: ['sandboxed_test.rx', '--cache-dir', cache_dir, '--json']
    })

    const swapped_sandboxed = requireEntry(swap_run.report.selected, 'sandboxed_test.rx')

    assert.notEqual(swapped_sandboxed.provider_bindings_digest, initial_sandboxed.provider_bindings_digest)
    assert.notEqual(swapped_sandboxed.cache_key, initial_sandboxed.cache_key)
    assert.equal(swapped_sandboxed.status, 'pass')

    const no_cache_run = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--no-test-cache', '--cache-dir', cache_dir, '--json']
    })

    assert.equal(no_cache_run.report.ok, true)
    assert.equal(no_cache_run.report.summary.cached, 0)
    assert.equal(no_cache_run.report.summary.passed, 4)

    for (const name of ['pure_test.rx', 'target_test.rx', 'sandboxed_test.rx', 'host_fs_test.rx']) {
        assert.equal(requireEntry(no_cache_run.report.selected, name).status, 'pass')
    }
})

test('BT-9 Test 3: 1-hop incremental routing (--changed & --all-reaching)', () => {
    const { workspace, cache_dir } = prepareWorkspace('test3_incremental')

    writeFiles(workspace, {
        'leaf.zx': `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in + 1
}
`,
        'mid.zx': `import leaf from "./leaf"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return leaf(in) + 10
}
`,
        'top.zx': `import mid from "./mid"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return mid(in) + 100
}
`,
        'unrelated.zx': `export type Input = void

export type Output = u64

export default function (in: Input): Output {
    return 7
}
`,
        'leaf_test.rx': `<Module>
    <Call fn="leaf" in={1} />
    <Return value={$ctx.leaf} />
</Module>
`,
        'mid_test.rx': `<Module>
    <Call fn="mid" in={1} />
    <Return value={$ctx.mid} />
</Module>
`,
        'top_test.rx': `<Module>
    <Call fn="top" in={1} />
    <Return value={$ctx.top} />
</Module>
`,
        'unrelated_test.rx': `<Module>
    <Call fn="unrelated" in={$in} />
    <Return value={$ctx.unrelated} />
</Module>
`
    })

    const one_hop = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--changed', 'leaf.zx', '--cache-dir', cache_dir, '--json']
    }).report

    assert.equal(one_hop.ok, true)
    assert.deepEqual(one_hop.selected.map(item => basename(item.entry)).sort(), ['leaf_test.rx', 'mid_test.rx'])
    assert.equal(requireSkipped(one_hop.skipped, 'top_test.rx').reason, 'not_in_1hop')
    assert.equal(requireSkipped(one_hop.skipped, 'unrelated_test.rx').reason, 'not_in_1hop')

    const all_reaching = runZxcTest({
        cwd: workspace,
        cli_args: ['.', '--changed', 'leaf.zx', '--all-reaching', '--cache-dir', cache_dir, '--json']
    }).report

    assert.equal(all_reaching.ok, true)
    assert.deepEqual(all_reaching.selected.map(item => basename(item.entry)).sort(), [
        'leaf_test.rx',
        'mid_test.rx',
        'top_test.rx'
    ])
    assert.equal(requireSkipped(all_reaching.skipped, 'unrelated_test.rx').reason, 'not_reaching')
})

test('BT-9 Test 4: Provider args sensitivity in provider_bindings_digest and cache_key', () => {
    const { workspace, cache_dir } = prepareWorkspace('test4_provider_args')

    writeFiles(workspace, {
        'tag_error.zx': `import log from "std:log"

export type Input = string

export type Context = { name: string }

export type Output = void

export default function (in: Input, { name }: Context): Output {
    log.error(\`[\${name}] \${in}\`)
}
`,
        'log_connected.zx': `import log from "std:log"

export type Input = void

export type Output = u64

export default function (in: Input): Output {
    log.error("connected")

    return 1
}
`,
        'args_test.rx': `<Module>
    <Args in={void} out={u64} />

    <Provider capability="logger" with="std:test/log">
        <Provider capability="logger.error" with="tag_error" args={{ name: "api" }}>
            <Call fn="log_connected" in={$in} />
        </Provider>
    </Provider>

    <Return value={$ctx.log_connected} />
</Module>
`
    })

    const first = runZxcTest({
        cwd: workspace,
        cli_args: ['args_test.rx', '--classify-only', '--cache-dir', cache_dir, '--json']
    }).report

    const first_entry = requireEntry(first.selected, 'args_test.rx')

    assert.notEqual(first_entry.provider_bindings_digest, '')

    writeFiles(workspace, {
        'args_test.rx': `<Module>
    <Args in={void} out={u64} />

    <Provider capability="logger" with="std:test/log">
        <Provider capability="logger.error" with="tag_error" args={{ name: "v2" }}>
            <Call fn="log_connected" in={$in} />
        </Provider>
    </Provider>

    <Return value={$ctx.log_connected} />
</Module>
`
    })

    const second = runZxcTest({
        cwd: workspace,
        cli_args: ['args_test.rx', '--classify-only', '--cache-dir', cache_dir, '--json']
    }).report

    const second_entry = requireEntry(second.selected, 'args_test.rx')

    assert.notEqual(second_entry.provider_bindings_digest, '')
    assert.notEqual(second_entry.provider_bindings_digest, first_entry.provider_bindings_digest)
    assert.notEqual(second_entry.cache_key, first_entry.cache_key)
})
