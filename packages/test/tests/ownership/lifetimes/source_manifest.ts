import { readFileSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'

const [base_path, source_path, output_path] = process.argv.slice(2)
const base = readFileSync(base_path, 'utf8')
const exports_block = /^exports:(?:\n  .*)*$/m

if (!exports_block.test(base)) throw new Error('Missing exports: section')

const manifest = base.replace(
    exports_block,
    `exports:
  ./loan_report: probe/build.rx
  ./loan_collect: probe/linear.zx
  ./loan_reads: genz/analysis/scope/reads/collect.rx
  ./loan_access: probe/access.zx
  ./loan_plan: probe/plan.zx`
)

const dependencies = /^dependencies:(?:\n  .*)*$/m

if (!dependencies.test(manifest)) throw new Error('Missing dependencies: section')

const requirement = JSON.stringify('workspace:' + resolve(source_path))
const output = manifest.replace(
    dependencies,
    block =>
        `${block
            .split('\n')
            .filter(line => !line.startsWith('  lint:'))
            .join('\n')}\n  probe: ${requirement}`
)

writeFileSync(output_path, output)
