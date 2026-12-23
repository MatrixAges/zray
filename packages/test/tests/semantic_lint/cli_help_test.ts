import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { test } from 'node:test'

const executable = resolve(process.argv[2])
const docPaths = process.argv.slice(3).map(item => resolve(item))

function runCli(argv: Array<string>) {
    const result = spawnSync(executable, argv, {
        encoding: 'utf8',
        timeout: 10_000
    })

    assert.ifError(result.error)
    assert.equal(result.signal, null, result.stderr)

    return result
}

const errorCases: Array<[string, Array<string>]> = [
    ['empty args', []],
    ['unknown root option', ['--bogus']],
    ['duplicate flag', ['build', 'a.rx', '--out', 'a', '--out', 'b']],
    ['build missing --out', ['build', 'a.rx']],
    ['fpga missing --out', ['fpga', 'a.zx']],
    ['invalid --mode', ['build', 'a.rx', '--out', 'a', '--mode', 'bad']],
    ['invalid --optimize', ['build', 'a.rx', '--out', 'a', '--optimize', 'bad']],
    ['--run without --watch', ['build', 'a.rx', '--out', 'a', '--run']],
    ['-- forwarding without --run', ['build', 'a.rx', '--out', 'a', '--', 'foo']],
    ['invalid --max-lines', ['lint', 'a.zx', '--max-lines', 'abc']],
    ['pkg missing subcommand', ['pkg']],
    ['pkg unknown subcommand', ['pkg', 'bogus']]
]

for (const [label, argv] of errorCases) {
    test(`cli error / ${label}`, () => {
        const result = runCli(argv)
        assert.equal(result.status, 1, `${label}: stdout=${result.stdout} stderr=${result.stderr}`)
        assert.equal(result.stdout, '')
        assert.match(result.stderr, /^error: .+\nusage: zxc\b/m)
    })
}

test('cli error / build application mode rejects non-.rx entrypoints', () => {
    const dir = mkdtempSync(join(tmpdir(), 'zxc-app-entry-'))

    try {
        const source = join(dir, 'foo.zx')
        const manifest = join(dir, 'pkg.yaml')
        const output = join(dir, 'app')

        writeFileSync(source, 'export const value: u32 = 1\n')
        writeFileSync(manifest, 'name: sample\nversion: 0.0.0\nexports:\n  .: foo.zx\n')

        for (const argv of [
            ['build', source, '--out', output],
            ['build', source, '--mode', 'app', '--out', output],
            ['build', manifest, '--out', output]
        ]) {
            const result = runCli(argv)

            assert.equal(result.status, 1, result.stderr)
            assert.match(result.stderr, /application build requires a \.rx entrypoint/)
            assert.equal(result.stdout, '')
            assert.equal(existsSync(output), false)
        }
    } finally {
        rmSync(dir, { recursive: true, force: true })
    }
})

test('commandsInfo / registered commands match CLI docs and help output', () => {
    const jsonRes = runCli(['--commands-json'])
    assert.equal(jsonRes.status, 0, jsonRes.stderr)
    assert.equal(jsonRes.stderr, '')

    const entries = JSON.parse(jsonRes.stdout) as Array<{ path: string; summary: string }>
    assert.ok(Array.isArray(entries))

    const seen = new Set<string>()
    for (const entry of entries) {
        assert.match(entry.path, /^zxc(?: [a-z][a-z0-9-]*)*$/)
        assert.ok(entry.summary.trim(), `empty summary for ${entry.path}`)
        assert.equal(seen.has(entry.path), false, `duplicate path ${entry.path}`)
        seen.add(entry.path)
    }

    assert.ok(seen.has('zxc'))
    const listed = new Set(['zxc'])

    for (const path of seen) {
        const args = path.split(' ').slice(1)
        const help = runCli([...args, '--help'])

        assert.equal(help.status, 0, help.stderr)
        assert.equal(help.stderr, '')
        assert.match(help.stdout, new RegExp(`^usage: ${path}(?=\\s|$)`, 'm'))

        const short = runCli([...args, '-h'])

        assert.equal(short.status, 0, short.stderr)
        assert.equal(short.stderr, '')
        assert.equal(short.stdout, help.stdout, path)

        const commands = help.stdout.split(/^Commands:\r?\n/m)[1]?.split(/\r?\n\r?\n/)[0] ?? ''

        for (const match of commands.matchAll(/^  ([a-z][a-z0-9-]*)(?=\s|$)/gm)) {
            listed.add(`${path} ${match[1]}`)
        }
    }

    assert.ok(listed.size > 1, 'root help lists no commands')
    assert.deepEqual(listed, seen)

    assert.equal(docPaths.length, 6)
    const cliDocFiles = [docPaths[0], docPaths[2], docPaths[3], docPaths[4], docPaths[5]]

    for (const filePath of cliDocFiles) {
        const content = readFileSync(filePath, 'utf8')
        const documented = new Set(['zxc'])

        // Tables and lists document leaf commands. Include their parent paths.
        for (const match of content.matchAll(/^[|-] `(zxc(?: [a-z][a-z0-9-]*)+)(?: <[^>]+>)?`/gm)) {
            const parts = match[1].split(' ')

            for (let i = 2; i <= parts.length; i++) documented.add(parts.slice(0, i).join(' '))
        }

        assert.deepEqual(documented, seen, filePath)
    }

    const stdReadme = readFileSync(docPaths[1], 'utf8')
    assert.ok(stdReadme.includes('std:cli'))
    assert.ok(stdReadme.includes('commandsInfo'))
    assert.ok(stdReadme.includes('"kind": "source"'))
})
