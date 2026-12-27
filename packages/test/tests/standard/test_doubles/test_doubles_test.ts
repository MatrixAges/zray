import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readdirSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { test } from 'node:test'

const compiler = resolve(process.argv[2])
const cwd = resolve(process.argv[3])
const uuidV4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
const url = 'https://api.example.test/v1/items'

function build(name: string, business: string, entry: string) {
    const source = name + '_entry.rx'
    const binary = join(cwd, name + (process.platform === 'win32' ? '.exe' : ''))

    writeFileSync(join(cwd, name + '.zx'), business)
    writeFileSync(join(cwd, source), entry)

    const result = spawnSync(compiler, ['build', source, '--mode', 'app', '--out', binary], {
        cwd,
        encoding: 'utf8',
        timeout: 180_000
    })

    assert.ifError(result.error)
    assert.equal(result.status, 0, result.stderr + result.stdout)

    return (args: string[] = [], limitMs?: number) => {
        const before = readdirSync(cwd)
        const start = performance.now()
        const run = spawnSync(binary, args, { cwd, encoding: 'utf8', timeout: 1000 })
        const elapsed = performance.now() - start

        assert.ifError(run.error)
        assert.equal(run.status, 0, run.stderr)
        assert.equal(run.stderr, '')
        assert.deepEqual(readdirSync(cwd), before)

        if (limitMs !== undefined) {
            assert.ok(elapsed < limitMs, `${name} took ${elapsed} ms`)
        }

        return JSON.parse(run.stdout)
    }
}

test('fs keeps seeded, copied and renamed files in memory', () => {
    const run = build(
        'archive',
        `import fs from "std:fs"

export type Input = void

export type Output = {
    text: string,
    size: u64,
    names: string[],
    missing: bool
}

export default function (in: Input): Output {
    const text = fs.readText({ path: "seed.txt", max_bytes: 64 })

    fs.mkdir({ path: "archive_data", recursive: false })
    fs.writeText({ path: "archive_data/source", text })
    fs.copyFile({ from: "archive_data/source", to: "archive_data/copy", exclusive: true })
    fs.rename({ from: "archive_data/copy", to: "archive_data/saved" })
    fs.unlink("archive_data/source")

    const saved = fs.stat("archive_data/saved")
    const names = fs.readdir("archive_data")
    const removed = fs.readFileOptional("archive_data/source")

    return {
        text,
        size: saved.size,
        names,
        missing: removed.is_null
    }
}
`,
        `<Module>
    <Provider capability="fs" with="std:test/fs" />

    <Call fn="std:test/fs.seedText" in={{ path: "seed.txt", content: "invoice" }} />
    <Call fn="archive" in={$in} />
    <Call fn="std:test/fs.snapshotText" in="archive_data/saved" />
    <Call fn="std:test/fs.hasFile" in="archive_data/saved" />

    <Return
        value={{ result: $ctx.archive, saved: $ctx.snapshotText, exists: $ctx.hasFile }}
    />
</Module>
`
    )

    assert.deepEqual(run(), {
        result: { text: 'invoice', size: 7, names: ['saved'], missing: true },
        saved: 'invoice',
        exists: true
    })
})

test('fs maps seeded UTF-8 and preserves invalid bytes only in binary mode', () => {
    const run = build(
        'mapped_files',
        `import fs from "std:fs"

export type Input = void

export type Output = {
    text: string,
    same_bytes: bool,
    raw: bool,
    rejected: bool
}

export default function (in: Input): Output {
    const text = fs.mapFile("seed.txt")
    const bytes = fs.mapFileBytes("seed.txt")
    const binary: u8[] = [255, 0, 128]

    fs.writeFile({ path: "raw.bin", data: binary })

    const raw = fs.mapFileBytes("raw.bin")

    const [err, _] = try fs.mapFile("raw.bin")

    return {
        text,
        same_bytes: bytes == text.bytes,
        raw: raw == binary,
        rejected: err.is_not_null && err.name == "InvalidUtf8"
    }
}
`,
        `<Module>
    <Provider capability="fs" with="std:test/fs" />

    <Call fn="std:test/fs.seedText" in={{ path: "seed.txt", content: "café 茶" }} />
    <Call fn="mapped_files" in={$in} />

    <Return value={$ctx.mapped_files} />
</Module>
`
    )

    assert.deepEqual(run(), { text: 'café 茶', same_bytes: true, raw: true, rejected: true })
})

for (const capability of ['clock', 'time']) {
    test(`${capability} advances five seconds without waiting`, () => {
        const run = build(
            'delay',
            `import time from "std:time"

export type Input = void

export type Output = { start: u64, unix: i64, delta: u64 }

export default function (in: Input): Output {
    const start = time.monotonicNs()
    const unix = time.nowUnixNs()

    time.sleepMs(5000)

    const end = time.monotonicNs()

    return { start, unix, delta: end - start }
}
`,
            `<Module>
    <Provider capability="${capability}" with="std:test/clock" />

    <Call fn="std:test/clock.setMonotonicNs" in={123} />
    <Call fn="std:test/clock.setUnixNs" in={456} />
    <Call fn="delay" in={$in} />
    <Call fn="std:test/clock.sleepCount" in={$in} />

    <Return value={{ result: $ctx.delay, sleeps: $ctx.sleepCount }} />
</Module>
`
        )

        assert.deepEqual(run([], 50), {
            result: { start: 123, unix: 456, delta: 5_000_000_000 },
            sleeps: 1
        })
    })
}

test('random reseeding replays bytes and UUIDs within one process', () => {
    writeFileSync(join(cwd, 'first.rx'), '<Module fn="./draw" />\n')

    const run = build(
        'draw',
        `import random from "std:random"

export type Input = void

export type Output = { bytes: u8[], uuid: string }

export default function (in: Input): Output {
    const bytes = random.randomBytes(8)
    const uuid = random.randomUuidV4()

    return { bytes, uuid }
}
`,
        `<Module>
    <Provider capability="random" with="std:test/random" />

    <Call fn="std:test/random.setSeed" in={42} />

    <Call module="first" />

    <Call fn="std:test/random.setSeed" in={$in} />

    <Call fn="draw" />

    <Return value={{ first: $ctx.first, next: $ctx.draw }} />
</Module>
`
    )

    const same = run(['42'])
    const changed = run(['99'])

    for (const sample of [same.first, changed.next]) {
        assert.match(sample.uuid, uuidV4)
        assert.ok(Array.isArray(sample.bytes))
        assert.equal(sample.bytes.length, 8)
        assert.ok(sample.bytes.every((byte: number) => Number.isInteger(byte) && byte >= 0 && byte <= 255))
    }

    assert.deepEqual(same.first, same.next)
    assert.deepEqual(same.first, changed.first)
    assert.notDeepEqual(same.first.bytes, changed.next.bytes)
    assert.notEqual(same.first.uuid, changed.next.uuid)
})

test('http records a POST and serves its registered response', () => {
    const run = build(
        'submit',
        `import http from "std:http"
import { Method } from "std:http"

export type Input = void

export type Output = { status: u16, body: u8[] }

export default function (in: Input): Output {
    const response = http.request({
        url: "https://api.example.test/v1/items",
        method: Method.Post,
        headers: [],
        body: "item".bytes,
        max_body_bytes: 1024,
        max_header_bytes: 4096
    })

    return { status: response.status, body: response.body }
}
`,
        `<Module>
    <Provider capability="http" with="std:test/http" />

    <Call
        fn="std:test/http.registerTextRoute"
        in={{ url: "${url}", status: 201, body: "created" }}
    />

    <Call fn="submit" in={$in} />
    <Call fn="std:test/http.recordedRequests" in={$in} />

    <Return value={{ response: $ctx.submit, requests: $ctx.recordedRequests }} />
</Module>
`
    )

    assert.deepEqual(run(), {
        response: { status: 201, body: [...Buffer.from('created')] },
        requests: [{ url, method: 'Post', headers: [], body: [...Buffer.from('item')] }]
    })
})

for (const capability of ['log', 'logger']) {
    test(`${capability} captures ordered entries without writing stderr`, () => {
        const run = build(
            'report',
            `import log from "std:log"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    log.debug("starting")
    log.info("ready")
    log.warn("retry")
    log.error("failed")
}
`,
            `<Module>
    <Provider capability="${capability}" with="std:test/log" />

    <Call fn="report" in={$in} />
    <Call fn="std:test/log.entries" in={$in} />
    <Call fn="std:test/log.count" in={$in} />

    <Return value={{ entries: $ctx.entries, count: $ctx.count }} />
</Module>
`
        )

        assert.deepEqual(run(), {
            entries: [
                { level: 'debug', message: 'starting' },
                { level: 'info', message: 'ready' },
                { level: 'warn', message: 'retry' },
                { level: 'error', message: 'failed' }
            ],
            count: 4
        })
    })
}

test('one service shares all five providers with its RX caller', () => {
    const run = build(
        'publish',
        `import fs from "std:fs"
import http from "std:http"
import { Method } from "std:http"
import log from "std:log"
import random from "std:random"
import time from "std:time"

export type Input = void

export type Output = { id: string, status: u16 }

export default function (in: Input): Output {
    const endpoint = fs.readText({ path: "endpoint.txt", max_bytes: 128 })
    const stamp = time.nowUnixNs()
    const id = random.randomUuidV4()
    const audit = \`\${stamp}:\${id}\`

    const response = http.request({
        url: endpoint,
        method: Method.Post,
        headers: [],
        body: audit.bytes,
        max_body_bytes: 1024,
        max_header_bytes: 4096
    })

    log.info(audit)
    fs.writeFile({ path: "receipt.txt", data: response.body })

    return { id, status: response.status }
}
`,
        `<Module>
    <Provider capability="fs" with="std:test/fs" />
    <Provider capability="clock" with="std:test/clock" />
    <Provider capability="random" with="std:test/random" />
    <Provider capability="http" with="std:test/http" />
    <Provider capability="log" with="std:test/log" />

    <Call
        fn="std:test/fs.seedText"
        in={{ path: "endpoint.txt", content: "${url}" }}
    />

    <Call fn="std:test/clock.setUnixNs" in={123456789} />
    <Call fn="std:test/random.setSeed" in={42} />

    <Call
        fn="std:test/http.registerTextRoute"
        in={{ url: "${url}", status: 202, body: "accepted" }}
    />

    <Call fn="publish" in={$in} />
    <Call fn="std:test/log.entries" in={$in} />
    <Call fn="std:test/http.recordedRequests" in={$in} />
    <Call fn="std:test/fs.snapshotText" in="receipt.txt" />

    <Return
        value={{
            result: $ctx.publish,
            logs: $ctx.entries,
            requests: $ctx.recordedRequests,
            receipt: $ctx.snapshotText
        }}
    />
</Module>
`
    )

    const output = run()

    // First 16 little-endian Xoshiro256++ bytes for seed 42 with UUID v4 bits set.
    const id = '9f687644-4f4d-46d0-9137-6f5774419e51'

    const audit = `123456789:${id}`

    assert.deepEqual(output, {
        result: { id, status: 202 },
        logs: [{ level: 'info', message: audit }],
        requests: [{ url, method: 'Post', headers: [], body: [...Buffer.from(audit)] }],
        receipt: 'accepted'
    })
    assert.deepEqual(run(), output)
})

test('a local log provider shares its state without a State declaration', () => {
    writeFileSync(
        join(cwd, 'custom_log.state.zx'),
        `import { createState } from "std:state"

export type LogState = { message: string }

export default createState<LogState>({
    name: "custom_log",
    initialState: { message: "" }
})
`
    )

    writeFileSync(
        join(cwd, 'record_message.zx'),
        `import { useState } from "std:state"

import log from "./custom_log.state"

export type Input = string

export type Output = void

export default function (in: Input): Output {
    const [_, set_log] = useState(log)

    set_log({ message: in })
}
`
    )

    writeFileSync(
        join(cwd, 'log_snapshot.zx'),
        `import { useState } from "std:state"

import log from "./custom_log.state"

export type Input = void

export type Output = string

export default function (in: Input): Output {
    const [snap, _] = useState(log)

    return snap.message
}
`
    )

    writeFileSync(
        join(cwd, 'custom_log.zx'),
        `export { default as snapshot } from "./log_snapshot"
export { default as debug } from "./record_message"
export { default as error } from "./record_message"
export { default as info } from "./record_message"
export { default as warn } from "./record_message"
`
    )

    const run = build(
        'local_report',
        `import log from "std:log"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    log.info("ready")
}
`,
        `<Module>
    <Provider capability="log" with="./custom_log" />

    <Call fn="local_report" in={$in} />
    <Call fn="custom_log.snapshot" in={$in} />

    <Return value={$ctx.snapshot} />
</Module>
`
    )

    assert.equal(run(), 'ready')
})
