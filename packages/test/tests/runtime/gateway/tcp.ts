import assert from 'node:assert/strict'
import { createConnection } from 'node:net'
import type { Check, Gateway } from './types.ts'

function encodeFrame(payload: Buffer): Buffer {
    const out = Buffer.allocUnsafe(4 + payload.length)

    out.writeUInt32BE(payload.length, 0)
    payload.copy(out, 4)

    return out
}

class TcpFramedClient {
    private readonly socket: ReturnType<typeof createConnection>
    private buffer = Buffer.alloc(0)
    private waiters: Array<() => void> = []
    private closed = false

    constructor(socket: ReturnType<typeof createConnection>) {
        this.socket = socket
        socket.on('data', (chunk: Buffer) => {
            this.buffer = Buffer.concat([this.buffer, chunk])
            this.notify()
        })
        socket.on('close', () => {
            this.closed = true
            this.notify()
        })
        socket.on('error', () => {
            this.closed = true
            this.notify()
        })
    }

    private notify() {
        const list = this.waiters
        this.waiters = []

        for (const fn of list) fn()
    }

    private async ensure(bytes: number): Promise<void> {
        while (this.buffer.length < bytes) {
            if (this.closed) throw new Error(`Unexpected EOF waiting for ${bytes} bytes (got ${this.buffer.length})`)

            await new Promise<void>(resolve => this.waiters.push(resolve))
        }
    }

    async readFrame(): Promise<Buffer> {
        await this.ensure(4)

        const len = this.buffer.readUInt32BE(0)

        await this.ensure(4 + len)

        const payload = Buffer.from(this.buffer.subarray(4, 4 + len))
        this.buffer = this.buffer.subarray(4 + len)

        return payload
    }

    async waitClosed(): Promise<boolean> {
        while (!this.closed) {
            await new Promise<void>(resolve => this.waiters.push(resolve))
        }

        return true
    }

    write(data: Buffer) {
        this.socket.write(data)
    }

    destroy() {
        this.socket.destroy()
    }
}

async function openTcp(port: number): Promise<TcpFramedClient> {
    const socket = createConnection({ host: '127.0.0.1', port })

    await new Promise<void>((resolve, reject) => {
        socket.once('connect', resolve)
        socket.once('error', reject)
    })

    return new TcpFramedClient(socket)
}

export default async function checkTcp(args: { gateway: Gateway; check: Check }) {
    const { gateway, check } = args

    await check('TCP Gateway handles pipelined /echo frames including 64 KB payloads and /void', async () => {
        const client = await openTcp(gateway.port)

        try {
            const small = { message: 'tcp binary 🌿', count: 11 }
            const large = { message: 'T'.repeat(65536), count: 77 }

            client.write(
                Buffer.concat([
                    encodeFrame(Buffer.from(`/echo\n${JSON.stringify(small)}`)),
                    encodeFrame(Buffer.from('/void\n')),
                    encodeFrame(Buffer.from(`/echo\n${JSON.stringify(large)}`))
                ])
            )

            const r1 = JSON.parse((await client.readFrame()).toString())
            const r2 = JSON.parse((await client.readFrame()).toString())
            const r3 = JSON.parse((await client.readFrame()).toString())

            assert.deepEqual(r1, small)
            assert.equal(r2, 7)
            assert.deepEqual(r3, large)

            client.write(encodeFrame(Buffer.from('/missing\n')))

            const r4 = (await client.readFrame()).toString()

            assert.equal(r4, 'not found')
        } finally {
            client.destroy()
        }
    })

    await check('TCP Gateway shares State across concurrent clients and disconnects oversized frames', async () => {
        const writer = await openTcp(gateway.port)
        const reader = await openTcp(gateway.port)
        const bad = await openTcp(gateway.port)

        try {
            writer.write(encodeFrame(Buffer.from('/advance\n4')))

            const updated = JSON.parse((await writer.readFrame()).toString())

            assert.equal(updated.value, 7)
            assert.deepEqual(updated.history, [9])

            reader.write(encodeFrame(Buffer.from('/state\n')))

            const snap = JSON.parse((await reader.readFrame()).toString())

            assert.equal(snap.primary.value, 7)
            assert.deepEqual(snap.primary.history, [9])

            const over = Buffer.alloc(4)
            over.writeUInt32BE(131073, 0)
            bad.write(over)

            assert.equal(await bad.waitClosed(), true)
        } finally {
            writer.destroy()
            reader.destroy()
            bad.destroy()
        }
    })
}
