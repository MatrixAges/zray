import type { TestContext } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { stringify } from 'yaml'
import writeArchive from '../package_native/archive.ts'
import app_entry from './app_entry.ts'

const executable = resolve(process.argv[2])
const version = '1.0.0'

type Policy = { caps?: Array<string>; allow_ffi?: boolean }
type Grant = Policy & { via: Array<string> }

export default function createFixture(context: TestContext) {
    const root = mkdtempSync(join(tmpdir(), 'zxc-firewall-'))
    context.after(() => rmSync(root, { recursive: true, force: true }))

    const project = join(root, 'consumer')
    const registry = join(root, 'registry')
    const index = join(registry, 'index.json')
    const output = join(root, process.platform === 'win32' ? 'app.exe' : 'app')
    const packages: Array<{ name: string; versions: Array<{ version: string; archive: string; sha256: string }> }> = []

    mkdirSync(project)
    mkdirSync(registry)
    writeFileSync(join(project, 'main_entry.rx'), app_entry)
    writeFileSync(join(project, 'data.txt'), 'firewall')

    function run(argv: Array<string>, options: { cwd?: string; command?: string; status?: number } = {}) {
        const { cwd = project, command = executable, status = 0 } = options
        const result = spawnSync(command, argv, {
            cwd,
            env: { ...process.env, ZXC_CACHE_DIR: join(root, 'cache') },
            encoding: 'utf8',
            timeout: 180_000
        })

        assert.ifError(result.error)
        assert.equal(result.signal, null)
        assert.equal(result.status, status, `${argv.join(' ')}\n${result.stderr}`)

        return result
    }

    function publish(name: string, files: Record<string, string | Buffer>) {
        const release = writeArchive(join(registry, `${name}.tgz`), files)
        packages.push({ name, versions: [{ version, ...release }] })
        writeFileSync(index, JSON.stringify({ format_version: 1, packages }))
    }

    function source(args: {
        name: string
        main: string
        fields?: Record<string, unknown>
        files?: Record<string, string>
    }) {
        const { name, main, fields, files } = args

        publish(name, {
            'pkg.yaml': stringify({ name, version, exports: { '.': 'main.zx' }, ...fields }),
            'main.zx': main,
            ...files
        })
    }

    function compile(name: string, modules: Record<string, string>) {
        const cwd = join(root, 'source')
        const published = join(root, 'published')
        mkdirSync(cwd)

        for (const [file, contents] of Object.entries(modules)) writeFileSync(join(cwd, file), contents)

        const manifest = { name, version, exports: { '.': 'add.zx', './io': 'io.zx' } }
        writeFileSync(join(cwd, 'pkg.yaml'), stringify(manifest))
        run(['build', 'pkg.yaml', '--mode', 'lib', '--out', published], { cwd })

        publish(name, {
            'pkg.yaml': readFileSync(join(published, 'pkg.yaml')),
            'library.zxcir': readFileSync(join(published, 'library.zxcir'))
        })
        rmSync(cwd, { recursive: true })
        rmSync(published, { recursive: true })
    }

    function install(args: { name: string; policy?: Policy; grants?: Array<Grant> }) {
        const { name, policy, grants } = args
        const requirement = '^1.0.0'
        const dependencies = { [name]: policy ? { version: requirement, ...policy } : requirement }

        writeFileSync(
            join(project, 'pkg.yaml'),
            stringify({ name: 'consumer', version, entry: 'main_entry.rx', dependencies, grants })
        )
        run(['pkg', 'install', '--index', index])
    }

    function verify(specifier: string, denied?: Array<RegExp>) {
        writeFileSync(
            join(project, 'main.zx'),
            `import run from "${specifier}"

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return run(in)
}
`
        )

        for (const argv of [
            ['check', 'main_entry.rx'],
            ['build', 'main_entry.rx', '--mode', 'app', '--out', output]
        ]) {
            const result = run(argv, { status: denied ? 1 : 0 })
            if (denied) for (const pattern of denied) assert.match(result.stderr, pattern)
        }
    }

    function execute(input: number) {
        return run([String(input)], { command: output }).stdout.trim()
    }

    return { source, compile, install, verify, execute }
}
