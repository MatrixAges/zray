import assert from 'node:assert/strict'
import { test } from 'node:test'
import createFixture from './firewall_fixture.ts'

const version = '^1.0.0'

function moduleSource(imports: string, body: string) {
    return `${imports}

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    ${body}
}
`
}

const reader = moduleSource('import fs from "std:fs"', 'return fs.readText({ path: "data.txt", max_bytes: in }).length')
const add = moduleSource('', 'return in + 1')

function denied(name: string, cap: string) {
    return [
        new RegExp(`package '${name}' uses unauthorized capability '${cap}'`),
        new RegExp(`std:${cap}`),
        new RegExp(`dependencies:\\s+${name}:\\s+version: [^\\n]+\\s+caps: \\[${cap}\\]`)
    ]
}

test('direct dependency needs root fs permission to read a file', context => {
    const fixture = createFixture(context)
    const name = 'fs_reader'
    fixture.source({ name, main: reader })

    fixture.install({ name })
    fixture.verify(name, denied(name, 'fs'))

    fixture.install({ name, policy: { caps: ['fs'] } })
    fixture.verify(name)
    assert.equal(fixture.execute(32), '8')
})

test('only the root can grant capabilities to a transport through its client', context => {
    const fixture = createFixture(context)
    const name = 'http_client'
    const policy = { caps: ['time'] }
    const via = [name, 'tls_transport']
    const caps = ['fs', 'random']

    fixture.source({
        name: 'tls_transport',
        fields: { grants: [{ via: ['tls_transport'], caps }] },
        main: moduleSource(
            'import fs from "std:fs"\nimport random from "std:random"',
            `const text = fs.readText({ path: "data.txt", max_bytes: in })
    const bytes = random.randomBytes(in)

    return text.length + bytes.length`
        )
    })
    fixture.source({
        name,
        fields: {
            dependencies: { tls_transport: { version, caps } },
            grants: [{ via, caps }]
        },
        main: moduleSource(
            'import time from "std:time"\nimport transport from "tls_transport"',
            'return time.monotonicNs() + transport(in)'
        )
    })

    const route = [
        /http_client -> tls_transport uses unauthorized capability/,
        /grants:\s+- via: \[http_client, tls_transport\]/
    ]
    fixture.install({ name, policy })
    fixture.verify(name, [...route, /std:(fs|random)[\s\S]*caps: \[\1\]/])

    fixture.install({ name, policy, grants: [{ via: ['tls_transport'], caps }] })
    fixture.verify(name, route)

    fixture.install({ name, policy, grants: [{ via, caps: ['fs'] }] })
    fixture.verify(name, [...route, /std:random/, /caps: \[random\]/])

    fixture.install({ name, policy, grants: [{ via, caps }] })
    fixture.verify(name)
})

for (const [cap, body] of [
    ['time', 'return api.monotonicNs() + in'],
    ['log', 'api.info("hello")\n\n    return in'],
    ['process', 'return api.cwd().length + in'],
    [
        'child_process',
        `const result = api.spawnSync({
        command: "true",
        args: [],
        max_stdout_bytes: in,
        max_stderr_bytes: in
    })

    return result.stdout.length`
    ],
    [
        'http',
        `const result = api.request({
        url: "http://127.0.0.1:1",
        method: Method.Get,
        headers: [],
        max_body_bytes: in,
        max_header_bytes: in
    })

    return result.body.length`
    ]
]) {
    test(`external std:${cap} requires its matching permission`, context => {
        const fixture = createFixture(context)
        const name = 'service'
        const imports = `import api from "std:${cap}"` + (cap === 'http' ? '\nimport { Method } from "std:http"' : '')
        fixture.source({ name, main: moduleSource(imports, body) })

        fixture.install({ name })
        fixture.verify(name, denied(name, cap))

        fixture.install({ name, policy: { caps: [cap] } })
        fixture.verify(name)
    })
}

for (const transitive of [false, true]) {
    test(`${transitive ? 'transitive' : 'direct'} native declarations require root FFI approval`, context => {
        const fixture = createFixture(context)
        const name = transitive ? 'wrapper' : 'native_codec'
        fixture.source({
            name: 'native_codec',
            main: add,
            fields: { native_modules: [{ name: 'codec', path: 'codec.zig' }] },
            files: { 'codec.zig': 'pub const version = 1;\n' }
        })

        if (transitive) {
            fixture.source({
                name,
                main: moduleSource('import codec from "native_codec"', 'return codec(in)'),
                fields: { dependencies: { native_codec: { version, allow_ffi: true } } }
            })
        }

        fixture.install({ name })
        fixture.verify(
            name,
            transitive
                ? [/wrapper -> native_codec/, /grants:\s+- via: \[wrapper, native_codec\]\s+allow_ffi: true/]
                : [/dependencies:\s+native_codec:\s+version: [^\n]+\s+allow_ffi: true/]
        )

        if (transitive) fixture.install({ name, grants: [{ via: [name, 'native_codec'], allow_ffi: true }] })
        else fixture.install({ name, policy: { allow_ffi: true } })
        fixture.verify(name)

        if (!transitive) {
            fixture.install({ name, policy: { caps: ['c_ffi'] } })
            fixture.verify(name)
        }
    })
}

test('compiled archive checks only the selected export and its reachable capabilities', context => {
    const fixture = createFixture(context)
    const name = 'compiled_fs'
    fixture.compile(name, { 'add.zx': add, 'io.zx': reader })
    fixture.install({ name })

    fixture.verify(name)
    assert.equal(fixture.execute(32), '33')
    fixture.verify('compiled_fs/io', denied(name, 'fs'))

    fixture.install({ name, policy: { caps: ['fs'] } })
    fixture.verify('compiled_fs/io')
    assert.equal(fixture.execute(32), '8')
})
