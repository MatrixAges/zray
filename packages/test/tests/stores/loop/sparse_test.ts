import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

type Module = { name: string; imports: Array<string> }

const [zig, generated, observer, consumer] = process.argv.slice(2)
const directory = mkdtempSync(join(tmpdir(), 'zxc-sparse-store-'))

try {
    cpSync(generated, directory, { recursive: true })

    const manifest = join(directory, 'modules.json')
    const modules = JSON.parse(readFileSync(manifest, 'utf8')) as Array<Module>
    const application = modules.find(module => module.name === 'application')

    assert.ok(application)
    application.name = 'sparse_application'
    modules.push({ name: 'application', imports: ['sparse_application'] })

    const entry = join(directory, 'application.zig')
    renameSync(entry, join(directory, 'sparse_application.zig'))
    cpSync(observer, entry)
    writeFileSync(manifest, JSON.stringify(modules))

    const harness = fileURLToPath(new URL('../../rx/runtime/store/memory/run_test.ts', import.meta.url))
    const result = spawnSync(process.execPath, [harness, zig, directory, consumer], {
        env: { ...process.env, ZXC_RESIDENT_GENERATOR: '0' },
        stdio: 'inherit',
        timeout: 180_000
    })

    assert.ifError(result.error)
    assert.equal(result.signal, null)
    assert.equal(result.status, 0)
} finally {
    rmSync(directory, { recursive: true, force: true })
}
