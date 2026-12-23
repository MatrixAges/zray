import type { Json } from '../../../../src/shared/json.ts'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { readRows } from '../../../../src/shared/json.ts'

type Case = { id: string; input: Json; expected: { value?: Json; error?: string } }

const [compiler_path, source_path, optimize] = process.argv.slice(2)
const compiler = realpathSync(compiler_path)
const source = realpathSync(source_path)
const extension = process.platform === 'win32' ? '.exe' : ''
const platform = process.platform === 'win32' ? 'windows' : 'posix'
const { runtime } = JSON.parse(readFileSync(join(source, '../../../../suites.json'), 'utf8')) as {
    runtime: Array<{ path: string; platform?: string }>
}

const root = realpathSync(mkdtempSync(join(tmpdir(), 'zxc-url-library-')))
let total = 0

// The runtime suite checks every row. Cross the published ABI with a normal
// result, the largest successful payload, empty results and each error kind.
function representatives(rows: Case[]): Case[] {
    const selected = new Map<string, Case>()
    let largest: Case | undefined
    let size = -1

    for (const row of rows) {
        const { error, value } = row.expected
        const empty = value === null || value === false || value === '' || (Array.isArray(value) && !value.length)
        const kind = error ?? (empty ? 'empty' : 'value')

        if (!selected.has(kind)) selected.set(kind, row)
        if (error || empty) continue

        const length = JSON.stringify(row.input).length + JSON.stringify(value).length

        if (length > size) {
            largest = row
            size = length
        }
    }

    assert.ok(largest, 'missing successful URL case')
    return [...new Set([...selected.values(), largest])]
}

function run(args: { command: string; argv: Array<string>; expected_error?: string }): string {
    const { command, argv, expected_error } = args
    const result = spawnSync(command, argv, { cwd: root, encoding: 'utf8', timeout: 180_000 })

    assert.ifError(result.error)
    assert.equal(result.signal, null, result.stderr)

    if (expected_error) {
        assert.notEqual(result.status, 0, expected_error)
        assert.ok(result.stderr.includes(expected_error), result.stderr)
    } else assert.equal(result.status, 0, result.stderr)

    return result.stdout
}

try {
    writeFileSync(
        join(root, 'pkg.yaml'),
        'name: url-api-consumer\nversion: 0.0.0\nexports:\n  .: main.zx\ndependencies:\n  library: workspace:*\nworkspace:\n  packages: [library]\n'
    )
    writeFileSync(
        join(root, 'main.zx'),
        'import library from "library"\n\nimport type { Input, Output } from "library"\n\nexport default function (in: Input): Output {\n  return library(in)\n}\n'
    )

    writeFileSync(
        join(root, 'main_entry.rx'),
        '<Module>\n    <Call fn="main" in={$in} />\n\n    <Return value={$ctx.main} />\n</Module>\n'
    )

    for (const suite of runtime) {
        if (!suite.path.startsWith('standard/url/api/') || (suite.platform && suite.platform !== platform)) continue

        const relative = suite.path.slice('standard/url/api/'.length)
        const path = join(source, relative)
        const name = relative.replaceAll('/', '-')
        const output = join(root, `consume-${name}${extension}`)

        rmSync(join(root, 'library'), { recursive: true, force: true })
        run({
            command: compiler,
            argv: ['build', `${path}.zx`, '--mode', 'lib', '--out', join(root, 'library')]
        })

        const manifest = readFileSync(join(root, 'library', 'pkg.yaml'), 'utf8')

        assert.ok(manifest.includes('zxc_standard'), manifest)
        run({
            command: compiler,
            argv: ['build', join(root, 'main_entry.rx'), '--out', output, '--optimize', optimize]
        })

        const rows = representatives(readRows<Case>(`${path}.jsonl`))

        for (const row of rows) {
            const result = run({
                command: output,
                argv: [JSON.stringify(row.input)],
                expected_error: row.expected.error
            })

            if (!row.expected.error) {
                assert.deepEqual(JSON.parse(result), row.expected.value, row.id)
            }
        }

        total += rows.length
        console.log(`${name}: ${rows.length} published library cases passed`)
    }

    assert.ok(total > 0, 'no published URL APIs exercised')
    console.log(`${total} URL cases passed through published native dependencies and ZX consumers (${optimize})`)
} finally {
    rmSync(root, { recursive: true, force: true })
}
