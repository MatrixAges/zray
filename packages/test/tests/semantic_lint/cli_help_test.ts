import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { resolve } from 'node:path'
import { test } from 'node:test'

const executable = resolve(process.argv[2])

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
    ['duplicate flag', ['build', 'a.zx', '--out', 'a', '--out', 'b']],
    ['build missing --out', ['build', 'a.zx']],
    ['fpga missing --out', ['fpga', 'a.zx']],
    ['invalid --mode', ['build', 'a.zx', '--out', 'a', '--mode', 'bad']],
    ['invalid --optimize', ['build', 'a.zx', '--out', 'a', '--optimize', 'bad']],
    ['--run without --watch', ['build', 'a.zx', '--out', 'a', '--run']],
    ['-- forwarding without --run', ['build', 'a.zx', '--out', 'a', '--', 'foo']],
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
