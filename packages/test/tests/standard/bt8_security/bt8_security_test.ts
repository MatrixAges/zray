import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readdirSync, unlinkSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { test } from 'node:test'

const compiler = resolve(process.argv[2])
const cwd = resolve(process.argv[3])

function build(name: string, business: string, entry = `<Module fn="./${name}" />\n`) {
    const source = name + '_entry.rx'
    const binary = join(cwd, name + (process.platform === 'win32' ? '.exe' : ''))

    writeFileSync(join(cwd, name + '.zx'), business)
    writeFileSync(join(cwd, source), entry)

    const result = spawnSync(compiler, ['build', source, '--mode', 'app', '--out', binary], {
        cwd,
        env: { ...process.env, ZXC_RESIDENT_GENERATOR: '0' },
        encoding: 'utf8',
        timeout: 180_000
    })

    assert.ifError(result.error)
    assert.equal(result.status, 0, result.stderr + result.stdout)

    return (args: string[] = [], raw = false) => {
        const before = readdirSync(cwd)
        const options = { cwd, encoding: 'utf8', timeout: 5000 } as const

        // Node encodes argv as UTF-8. Use execv to pass the original filename bytes.
        const run = raw
            ? spawnSync(
                  'python3',
                  [
                      '-c',
                      String.raw`import os, sys
app = sys.argv[1]
os.execv(app, [app, "--mode=raw", "--", b"./bad\x80\xff.bin", b"./bad\x81\xff.bin"])
`,
                      binary
                  ],
                  options
              )
            : spawnSync(binary, args, options)

        assert.ifError(run.error)
        assert.equal(run.status, 0, run.stderr)
        assert.equal(run.stderr, '')
        assert.deepEqual(readdirSync(cwd), before)

        return JSON.parse(run.stdout)
    }
}

test('IoKind classifies filesystem failures and HTTP and process errors', () => {
    const run = build(
        'io_kinds',
        `import fs from "std:fs"
import http from "std:http"
import { IoKind } from "std:io_error"
import process from "std:process"

export type Input = void

export type Output = {
    missing: bool,
    directory: bool,
    occupied: bool,
    duplicate: bool,
    invalid: bool,
    network: bool[],
    child: bool[]
}

export default function (in: Input): Output {
    const dir = "occupied"
    const path = "occupied/item"

    fs.mkdir({ path: dir, recursive: false })
    fs.writeText({ path, text: "data" })

    const [err, _] = try fs.readFile({ path: "missing", max_bytes: 16 })
    const [read, _] = try fs.readFile({ path: dir, max_bytes: 16 })
    const [remove, _] = try fs.rmdir(dir)
    const [create, _] = try fs.mkdir({ path: dir, recursive: false })

    const nul: u8[] = [97, 0, 98]

    const [invalid, _] = try fs.statBytes(nul)

    fs.unlink(path)
    fs.rmdir(dir)

    return {
        missing: err.is_not_null && fs.classifyError(err.name) == IoKind.NotFound,
        directory: read.is_not_null && fs.classifyError(read.name) == IoKind.IsDirectory,
        occupied: remove.is_not_null && fs.classifyError(remove.name) == IoKind.NotEmpty,
        duplicate:
            create.is_not_null && fs.classifyError(create.name) == IoKind.AlreadyExists,
        invalid:
            invalid.is_not_null && fs.classifyError(invalid.name) == IoKind.InvalidInput,
        network: [
            http.classifyError("InvalidUrl") == IoKind.InvalidInput,
            http.classifyError("Timeout") == IoKind.TimedOut,
            http.classifyError("BrokenPipe") == IoKind.BrokenPipe,
            http.classifyError("WouldBlock") == IoKind.WouldBlock
        ],
        child: [
            process.classifyError("FileNotFound") == IoKind.NotFound,
            process.classifyError("BrokenPipe") == IoKind.BrokenPipe,
            process.classifyError("AccessDenied") == IoKind.PermissionDenied,
            process.classifyError("Timeout") == IoKind.TimedOut
        ]
    }
}
`
    )

    assert.deepEqual(run(), {
        missing: true,
        directory: true,
        occupied: true,
        duplicate: true,
        invalid: true,
        network: Array(4).fill(true),
        child: Array(4).fill(true)
    })
})

test('byte paths survive argv, flag parsing, native I/O and the fs provider', () => {
    const business = `import bytes from "std:bytes"
import cli from "std:cli"
import fs from "std:fs"
import process from "std:process"
import utf from "std:utf"

export type Input = void

export type Output = {
    mode: string,
    exact: bool,
    size: u64,
    moved: bool,
    removed: bool
}

export default function (in: Input): Output {
    const argv = process.argvBytes().tail
    const args = cli.parseBytes({ argv, value_flags: ["mode"] })
    const mode = args.flags.get("mode").or_empty
    const from = args.positionals[0]
    const to = args.positionals[1]

    const data: u8[] = [
        0, 128, 255, 42
    ]

    if (bytes.equals(mode, "raw".bytes)) {
        const dir: u8[] = "."

        const suffix: u8[] = [
            47, 98, 97, 100, 128, 255, 46, 98, 105, 110
        ]

        const expected = copy(dir).concat(suffix).value

        if (!bytes.equals(from, expected) || to[5] != 129) {
            throw error.LossyPath
        }
    }

    fs.writeFileBytes({ path: from, data })

    const first = fs.readFileBytes({ path: from, max_bytes: 4 })

    fs.renameBytes({ from, to })

    const [old, _] = try fs.statBytes(from)

    const stat = fs.statBytes(to)
    const second = fs.readFileBytes({ path: to, max_bytes: 4 })

    fs.unlinkBytes(to)

    const [gone, _] = try fs.statBytes(to)

    return {
        mode: utf.decode(mode),
        exact: bytes.equals(first, data) && bytes.equals(second, data),
        size: stat.size,
        moved: old.is_not_null && old.name == "FileNotFound",
        removed: gone.is_not_null && gone.name == "FileNotFound"
    }
}
`
    const native = build('byte_paths', business)
    const memory = build(
        'virtual_paths',
        business,
        `<Module>
    <Provider capability="fs" with="std:test/fs" />

    <Call fn="virtual_paths" in={$in} />

    <Return value={$ctx.virtual_paths} />
</Module>
`
    )
    const args = ['--mode', 'text', '--', '-source.bin', 'saved.bin']
    const expected = { mode: 'text', exact: true, size: 4, moved: true, removed: true }

    assert.deepEqual(native(args), expected)
    assert.deepEqual(memory(args), expected)

    if (process.platform === 'win32') return

    assert.deepEqual(memory([], true), { ...expected, mode: 'raw' })

    // Some POSIX volumes (including APFS) reject invalid UTF-8 names.
    const probe = Buffer.concat([Buffer.from(join(cwd, 'probe')), Buffer.from([0x80, 0xff])])

    try {
        writeFileSync(probe, '', { flag: 'wx' })
    } catch (error) {
        if (['EINVAL', 'EILSEQ'].includes((error as NodeJS.ErrnoException).code ?? '')) return
        throw error
    }

    unlinkSync(probe)
    assert.deepEqual(native([], true), { ...expected, mode: 'raw' })
})

test('SipHash-1-3 matches reference vectors at block and tail boundaries', () => {
    const run = build(
        'sip_vectors',
        `import hash from "std:hash"

import type { SipKey } from "std:hash"

export type Input = void

export type Output = bool[]

export default function (in: Input): Output {
    const key: SipKey = { k0: 0x0706050403020100, k1: 0x0f0e0d0c0b0a0908 }
    const buffer: u8[] = Array.withCapacity(63)

    const data = loop({ i: 0, buffer }, {
        while: s => s.i < 63,
        next: s => {
            s.buffer = s.buffer.appendAssumeCapacity(s.i.trunc_u8)
            s.i += 1
        },
        return: s => s.buffer
    })

    return [
        hash.siphash13({ key, data: [] }) == 0xabac0158050fc4dc,
        hash.siphash13({ key, data: data.slice(0, 1) }) == 0xc9f49bf37d57ca93,
        hash.siphash13({ key, data: data.slice(0, 7) }) == 0xd3927d989bb11140,
        hash.siphash13({ key, data: data.slice(0, 8) }) == 0x369095118d299a8e,
        hash.siphash13({ key, data: data.slice(0, 15) }) == 0xd320d86d2a519956,
        hash.siphash13({ key, data: data.slice(0, 16) }) == 0xcc4fdd1a7d908b66,
        hash.siphash13({ key, data }) == 0x9d199062b7bbb3a8
    ]
}
`
    )

    assert.deepEqual(run(), Array(7).fill(true))
})

test('secure maps retain colliding keys across deletion and growth and randomize by default', () => {
    // These four decimal strings hash to the final slot of the initial 16-slot table.
    const run = build(
        'secure_table',
        `import secure from "std:secure_map"

import type { Entry, SipKey } from "std:secure_map"

export type Input = void

export type Output = {
    deterministic: bool,
    randomized: bool,
    shifted: bool[],
    verified: u64,
    size: u64,
    keys: string[],
    entries: Entry[]
}

export default function (in: Input): Output {
    const seed: SipKey = { k0: 0x0706050403020100, k1: 0x0f0e0d0c0b0a0908 }
    const empty = secure.createWithKey(seed)
    const repeat = secure.createWithKey(seed)
    const digest = secure.hashKey({ map: empty, key: "11" })
    const left = secure.create()
    const right = secure.create()
    const a = secure.hashKey({ map: left, key: "11" })
    const b = secure.hashKey({ map: right, key: "11" })

    const one = secure.set({ map: empty, key: "11", value: "a" })
    const two = secure.set({ map: one, key: "32", value: "b" })
    const three = secure.set({ map: two, key: "61", value: "c" })
    const four = secure.set({ map: three, key: "94", value: "d" })
    const middle = secure.delete({ map: four, key: "32" })
    const head = secure.delete({ map: middle, key: "11" })
    const updated = secure.set({ map: head, key: "61", value: "new" })

    const shifted = [
        !secure.has({ map: middle, key: "32" }),
        secure.get({ map: middle, key: "61" }).or_empty == "c",
        secure.get({ map: middle, key: "94" }).or_empty == "d",
        secure.get({ map: head, key: "11" }).is_null,
        secure.has({ map: head, key: "61" }),
        secure.get({ map: head, key: "94" }).or_empty == "d",
        secure.size(updated) == 2
    ]

    const map = loop({ i: 0, table: updated }, {
        while: s => s.i < 256,
        next: s => {
            const key = \`item-\${s.i}\`
            const value = \`value-\${s.i}\`

            s.table = secure.set({ map: s.table, key, value })
            s.i += 1
        },
        return: s => s.table
    })

    const verified = loop({ i: 0 }, {
        while: s => s.i < 256,
        next: s => {
            const key = \`item-\${s.i}\`
            const value = \`value-\${s.i}\`

            if (secure.get({ map, key }).or_empty != value) {
                throw error.MissingEntry
            }

            s.i += 1
        },
        return: s => s.i
    })

    return {
        deterministic: digest == 0x8b80b08f711c985f &&
            digest == secure.hashKey({ map: repeat, key: "11" }),
        randomized: a != b,
        shifted,
        verified,
        size: secure.size(map),
        keys: secure.keys(map),
        entries: secure.entries(map)
    }
}
`
    )

    const result = run()
    const expected = [
        { key: '61', value: 'new' },
        { key: '94', value: 'd' },
        ...Array.from({ length: 256 }, (_, i) => ({ key: `item-${i}`, value: `value-${i}` }))
    ]

    assert.equal(result.deterministic, true)
    assert.equal(result.randomized, true)
    assert.deepEqual(result.shifted, Array(7).fill(true))
    assert.equal(result.verified, 256)
    assert.equal(result.size, expected.length)
    assert.deepEqual(result.keys.sort(), expected.map(entry => entry.key).sort())
    assert.equal(result.entries.length, expected.length)
    assert.deepEqual(new Set(result.entries), new Set(expected))
})
