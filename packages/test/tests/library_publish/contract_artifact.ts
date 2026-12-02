import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'

type FunctionTable = {
    roots: Array<number | null>
    control: Array<{
        block_first: Array<number>
        block_count: Array<number>
        statement_kinds: Array<string>
        statement_payloads: Array<number>
        results: Array<number | null>
    }>
    symbols: Array<{ names: Array<string> }>
    expressions: Array<{
        kinds: Array<string>
        lhs: Array<number>
        rhs: Array<number>
    }>
    contracts: Array<{ kinds: Array<string> }>
}
type Artifact = {
    exports: Array<{ name: string; function: number | null }>
    program: { functions: FunctionTable }
}

export default function breakIdentity(encoded: Buffer): Buffer {
    const [marker, original_digest, ...rest] = encoded.toString().split('\n')
    const text = rest.join('\n')
    assert.equal(marker, 'zxc.library.v2')
    assert.equal(original_digest, createHash('sha256').update(text).digest('hex'))
    const payload = JSON.parse(text) as Artifact
    const exported = payload.exports.find(entry => entry.name === '.')
    assert.ok(exported)
    assert.notEqual(exported.function, null)
    const functions = payload.program.functions
    const function_index = exported.function!

    assert.ok(functions.contracts[function_index].kinds.includes('Ensures'))

    const root = functions.roots[function_index]
    const control = functions.control[function_index]
    assert.notEqual(root, null)
    assert.equal(control.block_count[root!], 1)
    const statement = control.block_first[root!]
    assert.equal(control.statement_kinds[statement], 'Result')
    const result = control.results[control.statement_payloads[statement]]
    assert.notEqual(result, null)

    const expressions = functions.expressions[function_index]
    assert.equal(expressions.kinds[result!], 'Reference')
    const reference = expressions.lhs[result!]
    assert.equal(functions.symbols[function_index].names[reference], 'in')

    expressions.kinds[result!] = 'Integer'
    expressions.lhs[result!] = 0
    expressions.rhs[result!] = 0

    const modified = JSON.stringify(payload)
    const digest = createHash('sha256').update(modified).digest('hex')
    assert.notEqual(digest, original_digest)

    return Buffer.from(`${marker}\n${digest}\n${modified}`)
}
