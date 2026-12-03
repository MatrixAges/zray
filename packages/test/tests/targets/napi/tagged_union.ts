import type { Execute } from './load.ts'
import assert from 'node:assert/strict'

export default function checkTaggedUnion(execute: Execute): number {
    let count = 0

    const valid: Array<[unknown, unknown]> = [
        [{ tag: 'Empty' }, { tag: 'Empty' }],
        [
            { tag: 'Count', value: 0 },
            { tag: 'Count', value: 0 }
        ],
        [
            { tag: 'Count', value: -42 },
            { tag: 'Count', value: -42 }
        ],
        [
            { tag: 'Count', value: 0x7fffffff },
            { tag: 'Count', value: 0x7fffffff }
        ],
        [
            { tag: 'Label', value: '中\0🙂' },
            { tag: 'Label', value: '中\0🙂' }
        ],
        [
            { tag: 'Label', value: 'a'.repeat(512) },
            { tag: 'Label', value: 'a'.repeat(512) }
        ],
        [
            { tag: 'Note', value: null },
            { tag: 'Note', value: null }
        ],
        [
            { tag: 'Note', value: undefined },
            { tag: 'Note', value: null }
        ],
        [{ tag: 'Note' }, { tag: 'Note', value: null }],
        [
            { tag: 'Note', value: 'hello' },
            { tag: 'Note', value: 'hello' }
        ],
        [
            { tag: 'Pair', value: [true, 42] },
            { tag: 'Pair', value: [true, 42] }
        ]
    ]

    for (const [input, expected] of valid) {
        assert.deepEqual(execute(input), expected)
        count += 1
    }

    const invalid: Array<unknown> = [
        null,
        undefined,
        1,
        'Empty',
        {},
        { tag: 1 },
        { tag: 'Missing' },
        { tag: 'Count' },
        { tag: 'Count', value: 1.5 },
        { tag: 'Count', value: '1' },
        { tag: 'Label', value: 1 },
        { tag: 'Pair', value: [true] }
    ]

    for (const input of invalid) {
        assert.throws(() => execute(input), Error)
        assert.deepEqual(execute({ tag: 'Empty' }), { tag: 'Empty' })
        count += 1
    }

    return count
}
