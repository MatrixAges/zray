import { readFileSync, writeFileSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'

export default function appEntry(project: string, source: string): string {
    const path = join(project, source)

    if (!source.endsWith('.zx')) return path

    const stem = basename(path, '.zx')
    const entry = join(dirname(path), `${stem}_entry.rx`)
    const text = readFileSync(path, 'utf8')
    const voidInput = /^export type Input = void\s*$/m.test(text)
    const voidOutput =
        /^export type Output = void\s*$/m.test(text) || (voidInput && /^export type Output = Input\s*$/m.test(text))

    const input = ' in={$in}'
    const result = voidOutput ? '' : `\n\n    <Return value={$ctx.${stem}} />`

    writeFileSync(entry, `<Module>\n    <Call fn="${stem}"${input} />${result}\n</Module>\n`)

    return entry
}
