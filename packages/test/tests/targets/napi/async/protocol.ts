import assert from 'node:assert/strict'
import { join } from 'node:path'
import createInput from './input.ts'
import load from './load.ts'

export default async function checkProtocol(root: string): Promise<number> {
    const addon = load(join(root, 'addon.cjs'))
    let count = 0

    for (const values of [[], [createInput(), createInput()], [null], [{ ...createInput(), count: 1 }]]) {
        let pending: Promise<unknown> | undefined

        assert.doesNotThrow(() => {
            pending = addon.executeAsync(...values)
        })
        assert.ok(pending instanceof Promise)
        await assert.rejects(pending, Error)
        count += 1
    }

    for (const reason of [new Error('getter failure'), { marker: 'original' }, null, 17]) {
        const input = createInput()

        Object.defineProperty(input, 'name', {
            get() {
                throw reason
            }
        })
        await assert.rejects(addon.executeAsync(input), (error: unknown) => error === reason)
        count += 1
    }

    const input = createInput()

    Object.defineProperty(input, 'name', {
        get() {
            return addon.execute(createInput())
        }
    })
    await assert.rejects(addon.executeAsync(input), /ReentrantInvocation/)
    count += 1

    let reentrant: Promise<unknown> | undefined
    const nested = createInput()

    Object.defineProperty(nested, 'name', {
        get() {
            reentrant = addon.executeAsync(createInput())
            reentrant.catch(() => {})
            return 'outer'
        }
    })
    await addon.executeAsync(nested)
    assert.ok(reentrant)
    await assert.rejects(reentrant, /ReentrantInvocation/)
    count += 1

    let settled = false
    const pending = addon.executeAsync(createInput()).then(value => {
        settled = true
        return value
    })

    assert.equal(settled, false)
    assert.deepEqual(await pending, addon.execute(createInput()))
    assert.deepEqual(
        await addon.executeAsync(createInput()).then(() => addon.executeAsync(createInput())),
        addon.execute(createInput())
    )
    count += 2

    for (const [name, args, expected] of [
        ['void', [], undefined],
        ['no_input', [], 9n],
        ['no_output', [1n], undefined]
    ] as const) {
        const module = load(join(root, `${name}.cjs`))

        assert.equal(await module.executeAsync(...args), expected)
        await assert.rejects(module.executeAsync(...args, undefined), /InvalidArgumentCount/)
        count += 2
    }

    // Direct native napi_deferred Promise entrypoint on .node (no .cjs wrapper)
    const nativeAddon = load(join(root, 'addon.node'))
    const nativePending = nativeAddon.executeAsync(createInput())
    assert.ok(nativePending instanceof Promise)
    assert.deepEqual(await nativePending, nativeAddon.execute(createInput()))
    await assert.rejects(nativeAddon.executeAsync(), /InvalidArgumentCount/)
    await assert.rejects(nativeAddon.executeAsync({ ...createInput(), count: 1 }), Error)
    {
        const reason = { marker: 'native-deferred-getter' }
        const bad = createInput()
        Object.defineProperty(bad, 'name', {
            get() {
                throw reason
            }
        })
        await assert.rejects(nativeAddon.executeAsync(bad), (error: unknown) => error === reason)
    }
    count += 4

    const nativeSelect = load(join(root, 'select.node'))
    assert.equal(await nativeSelect.executeAsync({ values: [2n, 7n], index: 1n }), 7n)
    await assert.rejects(nativeSelect.executeAsync({ values: [], index: 0n }), /IndexOutOfBounds/)
    count += 2

    const nativeUnion = load(join(root, 'tagged_union.node'))
    for (const item of [
        { tag: 'Empty' },
        { tag: 'Count', value: -42 },
        { tag: 'Label', value: 'async-union-🌿' },
        { tag: 'Note', value: null },
        { tag: 'Pair', value: [true, 99] }
    ]) {
        assert.deepEqual(await nativeUnion.executeAsync(item), item)
        count += 1
    }
    await assert.rejects(nativeUnion.executeAsync({ tag: 'Missing' }), /InvalidUnionTag/)
    count += 1

    return count
}
