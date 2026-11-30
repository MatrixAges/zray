import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { test } from 'node:test'

const compiler = resolve(process.argv[2])
const fixtures = process.argv[3] ?? new URL('./fixtures/', import.meta.url)

test('a nested Store loop preserves the snapshot across a scan miss and later publications', () => {
    const directory = mkdtempSync(join(tmpdir(), 'zxc-store-loop-'))
    const application = join(directory, process.platform === 'win32' ? 'app.exe' : 'app')

    function run(command: string, args: Array<string>) {
        const result = spawnSync(command, args, {
            cwd: directory,
            encoding: 'utf8',
            env: { ...process.env, ZXC_RESIDENT_GENERATOR: '0' },
            timeout: 180_000
        })

        assert.ifError(result.error)
        assert.equal(result.signal, null, result.stderr)

        return result
    }

    try {
        cpSync(fixtures, directory, { recursive: true })

        const built = run(compiler, ['build', 'main.rx', '--out', application])

        assert.equal(built.status, 0, built.stderr)

        const input = {
            cursor: 0,
            limit: 3,
            index: 1,
            fail_at: null,
            probe: null,
            publish_at: null,
            probe_rounds: null,
            keep_slice: null,
            append: null,
            second_index: null,
            capture_at: null,
            captured: null
        }

        const success = run(application, [JSON.stringify(input)])

        assert.equal(success.status, 0, success.stderr)
        assert.deepEqual(JSON.parse(success.stdout), {
            cursor: 3,
            limit: 3,
            index: 1,
            before: [11, 12],
            after: [11, 9],
            right: [2, 3]
        })

        const failure = run(application, [JSON.stringify({ ...input, index: 2 })])

        assert.notEqual(failure.status, 0)
        assert.match(failure.stderr, /IndexOutOfBounds/)
    } finally {
        rmSync(directory, { recursive: true, force: true })
    }
})
