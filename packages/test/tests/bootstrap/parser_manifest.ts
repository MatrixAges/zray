import { readFileSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'

const [base_path, fixtures_path, output_path] = process.argv.slice(2)
const base = readFileSync(base_path, 'utf8')
const exports_block = /^exports:(?:\n  .*)*$/m

if (!exports_block.test(base)) throw new Error('Missing exports: section')

const manifest = base.replace(
    exports_block,
    `exports:
  ./template_direct: zx/frontend/parser/templates/prepare.rx
  ./template_module: zx/frontend/lexical.rx
  ./expression_direct: fixtures/expression_preparation/source.rx
  ./expression_module: zx/frontend/parser/prepare.rx
  ./type_plain: fixtures/type_parser/source.rx
  ./type_template: zx/frontend/parser/type.rx`
)

const dependencies = /^dependencies:(?:\n  .*)*$/m

if (!dependencies.test(manifest)) throw new Error('Missing dependencies: section')

const requirement = JSON.stringify('workspace:' + resolve(fixtures_path))
const output = manifest.replace(dependencies, block => `${block}\n  fixtures: ${requirement}`)

writeFileSync(output_path, output)
