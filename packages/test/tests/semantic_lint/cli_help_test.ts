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

const topCommands = ['build', 'format', 'lint', 'check', 'verify', 'fpga', 'pkg', 'check-rx', 'report-unreferenced']

const pkgSubcommands = ['init', 'install', 'inspect', 'workspace', 'graph', 'index', 'resolve']

test('cli help / root --help and -h list all top-level commands', () => {
    for (const flag of ['--help', '-h']) {
        const result = runCli([flag])
        assert.equal(result.status, 0, `${flag}: ${result.stderr}`)
        assert.equal(result.stderr, '')
        assert.match(result.stdout, /usage: zxc\b/)
        for (const cmd of topCommands) {
            assert.match(result.stdout, new RegExp(`\\b${cmd}\\b`))
        }
    }
})

for (const cmd of topCommands) {
    test(`cli help / zxc ${cmd} --help and -h`, () => {
        for (const flag of ['--help', '-h']) {
            const result = runCli([cmd, flag])
            assert.equal(result.status, 0, `${cmd} ${flag}: ${result.stderr}`)
            assert.equal(result.stderr, '')
            assert.match(result.stdout, new RegExp(`usage: zxc ${cmd}\\b`))
        }
    })
}

for (const sub of pkgSubcommands) {
    test(`cli help / zxc pkg ${sub} --help`, () => {
        const result = runCli(['pkg', sub, '--help'])
        assert.equal(result.status, 0, result.stderr)
        assert.equal(result.stderr, '')
        assert.match(result.stdout, new RegExp(`usage: zxc pkg ${sub}\\b`))
    })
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
    assert.equal(entries.length, 17)

    const seen = new Set<string>()
    for (const entry of entries) {
        assert.ok(entry.path.length > 0)
        assert.ok(entry.summary.length > 0, `empty summary for ${entry.path}`)
        assert.equal(seen.has(entry.path), false, `duplicate path ${entry.path}`)
        seen.add(entry.path)
    }

    const rootHelp = runCli(['--help'])
    const pkgHelp = runCli(['pkg', '--help'])
    assert.equal(rootHelp.status, 0)
    assert.equal(pkgHelp.status, 0)

    for (const cmd of topCommands) {
        assert.ok(seen.has(`zxc ${cmd}`), `missing zxc ${cmd} in commandsInfo`)
        assert.match(rootHelp.stdout, new RegExp(`\\b${cmd}\\b`))
    }
    for (const sub of pkgSubcommands) {
        assert.ok(seen.has(`zxc pkg ${sub}`), `missing zxc pkg ${sub} in commandsInfo`)
        assert.match(pkgHelp.stdout, new RegExp(`\\b${sub}\\b`))
    }

    assert.equal(docPaths.length, 6)
    const cliDocFiles = [docPaths[0], docPaths[2], docPaths[3], docPaths[4], docPaths[5]]
    const nonRootPaths = entries.map(item => item.path).filter(path => path !== 'zxc')

    for (const filePath of cliDocFiles) {
        const content = readFileSync(filePath, 'utf8')
        for (const cmdPath of nonRootPaths) {
            assert.ok(content.includes(cmdPath), `${filePath} missing command '${cmdPath}'`)
        }
    }

    const stdReadme = readFileSync(docPaths[1], 'utf8')
    assert.ok(stdReadme.includes('std:cli'))
    assert.ok(stdReadme.includes('commandsInfo'))
    assert.ok(stdReadme.includes('"kind": "source"'))
    assert.ok(stdReadme.includes('FS-1'))
})
