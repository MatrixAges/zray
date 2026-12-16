import { readFileSync, writeFileSync } from 'node:fs'

const [base_path, output_path] = process.argv.slice(2)
const base = readFileSync(base_path, 'utf8')
const exports_block = /^exports:(?:\n  .*)*$/m

if (!exports_block.test(base)) throw new Error('Missing exports: section')

const manifest = base.replace(
    exports_block,
    `exports:
  ./type_shards: backends/zig/output/type_shards/run.rx`
)

writeFileSync(output_path, manifest)
