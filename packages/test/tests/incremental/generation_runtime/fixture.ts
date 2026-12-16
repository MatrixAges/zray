import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readFileSync, readdirSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import app_entry from '../../package_install/app_entry.ts'
import Project from '../persistent_cache/fixture.ts'

function helperSource(increment: number) {
    return `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
  const step0 = in + ${increment}
  const step1 = step0 + 0
  const step2 = step1 + 0
  const step3 = step2 + 0
  const step4 = step3 + 0
  const step5 = step4 + 0
  const step6 = step5 + 0
  const step7 = step6 + 0
  const step8 = step7 + 0
  const step9 = step8 + 0
  const step10 = step9 + 0
  const step11 = step10 + 0
  const step12 = step11 + 0

  return step12
}
`
}

export default class Fixture extends Project {
    application = join(this.directory, process.platform === 'win32' ? 'application.exe' : 'application')

    constructor() {
        super()

        writeFileSync(join(this.directory, 'main_entry.rx'), app_entry)
    }

    override writeHelper(increment: number) {
        writeFileSync(join(this.directory, 'helper.zx'), helperSource(increment))
    }

    build(flags: Array<string> = []) {
        const result = spawnSync(
            resolve(process.argv[2]),
            ['build', 'main_entry.rx', '--out', this.application, '--cache-stats', ...flags],
            { cwd: this.directory, encoding: 'utf8', timeout: 180_000 }
        )

        assert.ifError(result.error)
        assert.equal(result.signal, null)
        assert.equal(result.status, 0, result.stderr)

        return result.stderr
    }

    execute(increment: number) {
        for (const input of [0, 7, 65535]) {
            const result = spawnSync(this.application, [String(input)], {
                cwd: this.directory,
                encoding: 'utf8',
                timeout: 10_000
            })

            assert.ifError(result.error)
            assert.equal(result.signal, null)
            assert.equal(result.status, 0, result.stderr)
            assert.equal(JSON.parse(result.stdout), input + increment)
        }
    }

    generationFiles() {
        const root = join(this.directory, '.zxc', 'cache', 'zig')
        const versions = readdirSync(root)

        assert.equal(versions.length, 1)

        return readdirSync(join(root, versions[0]))
            .map(name => join(root, versions[0], name))
            .sort()
    }

    snapshot() {
        return this.generationFiles().map(path => ({ path, content: readFileSync(path, 'hex') }))
    }
}

export function stats(stderr: string, expected: Array<number>) {
    const match = stderr.match(
        /zxc generation: generated=(\d+) reused=(\d+) loaded=(\d+) written=(\d+) discarded=(\d+) io_errors=(\d+)/
    )

    assert.ok(match, stderr)
    assert.deepEqual(match.slice(1).map(Number), expected)
}
