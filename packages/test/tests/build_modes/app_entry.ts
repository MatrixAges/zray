import { writeFileSync } from 'node:fs'
import { join } from 'node:path'

export default function writeAppEntry(project: string, stem: string): string {
    const entry = `${stem}_app.rx`

    writeFileSync(
        join(project, entry),
        `<Module>
    <Call fn="${stem}" in={$in} />

    <Return value={$ctx.${stem}} />
</Module>
`
    )

    return entry
}
