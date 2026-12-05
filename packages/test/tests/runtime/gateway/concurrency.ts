import { createConnection } from 'node:net'
import assert from 'node:assert/strict'
import type { Check, Gateway } from './types.ts'

function readHttpResponse(
    socket: ReturnType<typeof createConnection>,
    pending: { buf: Buffer }
): Promise<{
    status: number
    headers: Map<string, string>
    body: Buffer
}> {
    return new Promise((resolve, reject) => {
        const tryParse = () => {
            const boundary = pending.buf.indexOf('\r\n\r\n')

            if (boundary < 0) return false

            const lines = pending.buf.subarray(0, boundary).toString('latin1').split('\r\n')
            const status = Number(lines[0].split(' ')[1])
            const headers = new Map(
                lines.slice(1).map(line => {
                    const colon = line.indexOf(':')

                    return [line.slice(0, colon).toLowerCase(), line.slice(colon + 1).trim()] as const
                })
            )
            const body_start = boundary + 4
            const te = headers.get('transfer-encoding')?.toLowerCase()

            if (te === 'chunked') {
                const parts: Array<Buffer> = []
                let pos = body_start

                while (true) {
                    const line_end = pending.buf.indexOf('\r\n', pos)

                    if (line_end < 0) return false

                    const size = parseInt(
                        pending.buf.subarray(pos, line_end).toString('ascii').split(';')[0].trim(),
                        16
                    )

                    pos = line_end + 2

                    if (size === 0) {
                        if (pending.buf.length < pos + 2) return false
                        pending.buf = pending.buf.subarray(pos + 2)
                        cleanup()
                        resolve({ status, headers, body: Buffer.concat(parts) })

                        return true
                    }

                    if (pending.buf.length < pos + size + 2) return false
                    parts.push(pending.buf.subarray(pos, pos + size))
                    pos += size + 2
                }
            }

            const len = Number(headers.get('content-length') ?? '0')

            if (pending.buf.length < body_start + len) return false

            const body = pending.buf.subarray(body_start, body_start + len)

            pending.buf = pending.buf.subarray(body_start + len)
            cleanup()
            resolve({ status, headers, body })

            return true
        }

        const timer = setTimeout(() => {
            cleanup()
            reject(new Error('Keep-Alive response timed out'))
        }, 10_000)

        const onData = (chunk: Buffer) => {
            pending.buf = Buffer.concat([pending.buf, chunk])
            tryParse()
        }

        const onError = (err: Error) => {
            cleanup()
            reject(err)
        }

        const cleanup = () => {
            clearTimeout(timer)
            socket.off('data', onData)
            socket.off('error', onError)
        }

        if (tryParse()) return

        socket.on('data', onData)
        socket.on('error', onError)
    })
}

export default async function checkConcurrency(args: { gateway: Gateway; check: Check }) {
    const { gateway, check } = args

    await check('concurrent requests succeed while a Slowloris socket holds partial headers', async () => {
        const slow = createConnection({ host: '127.0.0.1', port: gateway.port })

        await new Promise<void>((resolve, reject) => {
            slow.once('connect', () => {
                slow.write('GET /void HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Slow: ')
                resolve()
            })
            slow.once('error', reject)
        })

        try {
            const responses = await Promise.all(
                Array.from({ length: 12 }, (_, idx) =>
                    gateway.request({
                        method: 'POST',
                        path: `/api/v1/echo?req=${idx}&mode=concurrent`,
                        body: JSON.stringify({ message: `worker-${idx}`, count: idx })
                    })
                )
            )

            for (let idx = 0; idx < responses.length; idx += 1) {
                assert.equal(responses[idx].status, 200)
                assert.deepEqual(JSON.parse(responses[idx].body.toString()), {
                    message: `worker-${idx}`,
                    count: idx
                })
            }
        } finally {
            slow.destroy()
        }
    })

    await check('Keep-Alive connection reuses one TCP socket across multiple requests', async () => {
        const socket = createConnection({ host: '127.0.0.1', port: gateway.port })
        const pending = { buf: Buffer.alloc(0) }

        await new Promise<void>((resolve, reject) => {
            socket.once('connect', resolve)
            socket.once('error', reject)
        })

        try {
            for (const [idx, path] of ['/void?seq=1', '/void/?seq=2', '/any?seq=3'].entries()) {
                const close_hdr = idx === 2 ? 'Connection: close\r\n' : ''

                socket.write(`GET ${path} HTTP/1.1\r\nHost: 127.0.0.1\r\n${close_hdr}\r\n`)

                const res = await readHttpResponse(socket, pending)

                assert.equal(res.status, 200)
                if (idx === 1) assert.equal(res.body.toString(), 'null')
                else assert.equal(res.body.toString(), '7')
            }
        } finally {
            socket.destroy()
        }
    })

    await check('Radix Trie dispatches shared-prefix routes with query strings', async () => {
        const [r1, r2, r3, r4] = await Promise.all([
            gateway.request({ path: '/void?k=1' }),
            gateway.request({ path: '/void/?k=2' }),
            gateway.request({ method: 'POST', path: '/scalar?x=1', body: '19' }),
            gateway.request({ path: '/state?snapshot=true' })
        ])

        assert.equal(r1.status, 200)
        assert.equal(r1.body.toString(), '7')
        assert.equal(r2.status, 200)
        assert.equal(r2.body.toString(), 'null')
        assert.equal(r3.status, 200)
        assert.equal(r3.body.toString(), '19')
        assert.equal(r4.status, 200)
    })

    await check('lock-free concurrent GET readers and POST writers preserve Store state consistency', async () => {
        const before = await gateway.request({ path: '/state' })
        assert.equal(before.status, 200)
        const initial_value = Number(JSON.parse(before.body.toString()).primary.value)

        const writers = 8
        const readers = 16
        const writer_loop = (async () => {
            for (let idx = 0; idx < writers; idx += 1) {
                const res = await gateway.request({
                    method: 'POST',
                    path: '/advance',
                    body: '1'
                })
                assert.equal(res.status, 200)
            }
        })()
        const reader_tasks = Array.from({ length: readers }, () => gateway.request({ path: '/state' }))
        const [_, ...reader_responses] = await Promise.all([writer_loop, ...reader_tasks])

        for (const res of reader_responses) {
            assert.equal(res.status, 200)
            const parsed = JSON.parse(res.body.toString())
            assert.ok(typeof parsed.primary.value === 'number' && parsed.primary.value >= initial_value)
            assert.ok(Array.isArray(parsed.primary.history))
            assert.ok(typeof parsed.secondary.value === 'number')
        }

        const after = await gateway.request({ path: '/state' })
        assert.equal(after.status, 200)
        assert.equal(Number(JSON.parse(after.body.toString()).primary.value), initial_value + writers)
    })
}
