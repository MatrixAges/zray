import { readFileSync, writeFileSync } from 'node:fs'

const [base_path, output_path] = process.argv.slice(2)
const manifest = JSON.parse(readFileSync(base_path, 'utf8')) as {
    entries: Array<{ path: string; name: string }>
}

manifest.entries = [{ path: 'zx/ir/canonical/functions/analyze.zx', name: 'analyze_effects' }]

writeFileSync(output_path, JSON.stringify(manifest))
