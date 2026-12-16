import assert from 'node:assert/strict'
import { cpSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { test } from 'node:test'
import { parse, stringify } from 'yaml'
import createFixture, { snapshot, solver, zig, writeAppEntry } from './fixture.ts'

type Metadata = {
    format_version: number
    library: string
    public_modules: Array<{ name: string; path: string; dependencies: Array<string> }>
}

const inputs = resolve(process.argv[4])

test('named-only multi-symbol barrel publishes and executes through ZX and Zig consumers', () => {
    const fixture = createFixture()

    try {
        rmSync(fixture.source, { recursive: true })
        cpSync(join(inputs, 'source'), fixture.source, { recursive: true })
        fixture.manifest({
            '.': 'barrel.zx',
            './math': 'math.zx'
        })

        const published = fixture.publish()
        assert.equal(published.status, 0, published.stderr)

        const files = snapshot(fixture.published)
        const metadata = JSON.parse(readFileSync(join(fixture.published, 'library.json'), 'utf8')) as Metadata
        const manifest = parse(readFileSync(join(fixture.published, 'pkg.yaml'), 'utf8')) as {
            library: string
            exports: Record<string, { module: string }>
        }

        assert.equal(metadata.format_version, 2)
        assert.equal(metadata.library, 'library.zxcir')
        assert.deepEqual(metadata.public_modules.map(module => module.name).sort(), ['.', './math'])
        assert.deepEqual(manifest.exports, {
            '.': { module: '.' },
            './math': { module: './math' }
        })
        assert.equal(
            Object.keys(files).some(name => /\.(zx|rx)$/.test(name)),
            false
        )

        for (const module of metadata.public_modules) {
            const source = readFileSync(join(fixture.published, module.path), 'utf8')
            assert.match(source, /pub const add =/)
            assert.match(source, /pub const scale =/)
            assert.match(source, /pub const increment =/)
            assert.match(source, /pub const default_bias =/)
            assert.match(source, /pub const Pair =/)
            assert.doesNotMatch(source, /pub (fn|const) execute\b/)
            assert.doesNotMatch(source, /pub const Input\b/)
        }

        const consumer = join(fixture.root, 'consumer')
        mkdirSync(join(consumer, 'pkgs'), { recursive: true })
        cpSync(fixture.published, join(consumer, 'pkgs/bundle'), { recursive: true })
        cpSync(join(inputs, 'consumer/main.zx'), join(consumer, 'main.zx'))
        writeAppEntry(consumer)
        writeFileSync(
            join(consumer, 'pkg.yaml'),
            stringify({
                name: 'consumer',
                version: '1.0.0',
                exports: { '.': 'main.zx' },
                workspace: { packages: ['pkgs/*'] },
                dependencies: { bundle: 'workspace:*' }
            })
        )
        rmSync(fixture.source, { recursive: true })
        rmSync(fixture.published, { recursive: true })
        assert.equal(existsSync(fixture.source), false)

        const application = join(consumer, process.platform === 'win32' ? 'application.exe' : 'application')
        const built = fixture.run({
            cwd: consumer,
            argv: ['build', 'main.rx', '--mode', 'app', '--out', application, '--solver', solver]
        })
        assert.equal(built.status, 0, built.stderr)

        const executed = fixture.run({
            command: application,
            cwd: consumer,
            argv: [JSON.stringify({ left: 4, right: 9, flag: true })]
        })
        assert.equal(executed.status, 0, executed.stderr)
        assert.deepEqual(JSON.parse(executed.stdout), {
            sum: 23,
            scaled: 36,
            next: 5,
            flipped: false
        })

        const zig_consumer = join(fixture.root, 'zig_consumer')
        cpSync(join(inputs, 'zig'), zig_consumer, { recursive: true })
        const direct = fixture.run({ command: zig, cwd: zig_consumer, argv: ['build', '--summary', 'all'] })
        assert.equal(direct.status, 0, direct.stderr)
        assert.match(direct.stderr, /2\/2 tests passed/)
    } finally {
        fixture.cleanup()
    }
})
