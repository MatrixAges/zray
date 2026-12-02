import { readFileSync, writeFileSync } from 'node:fs'

const [base_path, output_path] = process.argv.slice(2)
const manifest = JSON.parse(readFileSync(base_path, 'utf8')) as {
    entries: Array<{ path: string; name: string }>
}

manifest.entries = [{ path: 'backends/zig/output/type_shards/run.rx', name: 'type_shards' }]

writeFileSync(output_path, JSON.stringify(manifest))
