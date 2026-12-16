import assert from 'node:assert/strict'
import http2 from 'node:http2'
import type { Check, Gateway } from './types.ts'

function encodeGrpcFrame(payload: Buffer): Buffer {
    const out = Buffer.allocUnsafe(5 + payload.length)

    out[0] = 0
    out.writeUInt32BE(payload.length, 1)
    payload.copy(out, 5)

    return out
}

function decodeGrpcFrame(raw: Buffer): Buffer {
    assert.ok(raw.length >= 5, `Expected >= 5 gRPC bytes, got ${raw.length}`)
    assert.equal(raw[0], 0)

    const len = raw.readUInt32BE(1)

    assert.equal(raw.length, 5 + len)

    return raw.subarray(5)
}

function grpcUnary(
    client: http2.ClientHttp2Session,
    path: string,
    body: Buffer
): Promise<{ status: number | undefined; grpcStatus: string | undefined; payload: Buffer }> {
    return new Promise((resolve, reject) => {
        const chunks: Buffer[] = []
        let status: number | undefined
        let grpcStatus: string | undefined

        const req = client.request({
            ':method': 'POST',
            ':path': path,
            'content-type': 'application/grpc',
            te: 'trailers'
        })

        req.on('response', headers => {
            status = Number(headers[':status'])
            assert.equal(headers['content-type'], 'application/grpc')
        })

        req.on('data', (chunk: Buffer) => chunks.push(chunk))

        req.on('trailers', trailers => {
            const rawStatus = trailers['grpc-status']
            grpcStatus = Array.isArray(rawStatus) ? rawStatus[0] : rawStatus
        })

        req.on('end', () => {
            resolve({
                status,
                grpcStatus,
                payload: decodeGrpcFrame(Buffer.concat(chunks))
            })
        })

        req.on('error', reject)
        req.end(encodeGrpcFrame(body))
    })
}

function closeSession(client: http2.ClientHttp2Session): Promise<void> {
    return new Promise(resolve => {
        client.close(() => resolve())
    })
}

export default async function checkGrpc(args: { gateway: Gateway; check: Check }) {
    const { gateway, check } = args

    await check(
        'gRPC HTTP/2 Gateway multiplexes concurrent RPCs including 64 KB payloads and 404 -> grpc-status 12',
        async () => {
            const client = http2.connect(`http://127.0.0.1:${gateway.port}`)

            try {
                const small = { message: 'grpc h2 hello', count: 33 }
                const large = { message: 'R'.repeat(65536), count: 99 }

                const [r1, r2, r3, r4] = await Promise.all([
                    grpcUnary(client, '/echo', Buffer.from(JSON.stringify(small))),
                    grpcUnary(client, '/void', Buffer.alloc(0)),
                    grpcUnary(client, '/echo', Buffer.from(JSON.stringify(large))),
                    grpcUnary(client, '/missing', Buffer.alloc(0))
                ])

                assert.equal(r1.status, 200)
                assert.equal(r1.grpcStatus, '0')
                assert.deepEqual(JSON.parse(r1.payload.toString()), small)

                assert.equal(r2.status, 200)
                assert.equal(r2.grpcStatus, '0')
                assert.equal(JSON.parse(r2.payload.toString()), 7)

                assert.equal(r3.status, 200)
                assert.equal(r3.grpcStatus, '0')
                assert.deepEqual(JSON.parse(r3.payload.toString()), large)

                assert.equal(r4.status, 200)
                assert.equal(r4.grpcStatus, '12')
                assert.equal(r4.payload.toString(), 'not found')
            } finally {
                await closeSession(client)
            }
        }
    )

    await check('gRPC HTTP/2 Gateway shares State across separate sessions', async () => {
        const c1 = http2.connect(`http://127.0.0.1:${gateway.port}`)

        try {
            const adv = await grpcUnary(c1, '/advance', Buffer.from('4'))

            assert.equal(adv.grpcStatus, '0')
            assert.deepEqual(JSON.parse(adv.payload.toString()), {
                value: 7,
                history: [9],
                label: 'seed'
            })
        } finally {
            await closeSession(c1)
        }

        const c2 = http2.connect(`http://127.0.0.1:${gateway.port}`)

        try {
            const state = await grpcUnary(c2, '/state', Buffer.alloc(0))

            assert.equal(state.grpcStatus, '0')
            assert.deepEqual(JSON.parse(state.payload.toString()), {
                primary: { value: 7, history: [9], label: 'seed' },
                secondary: { value: 100, history: [80], label: 'other' }
            })
        } finally {
            await closeSession(c2)
        }
    })
}
