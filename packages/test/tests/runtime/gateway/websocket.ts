import assert from 'node:assert/strict'
import { createHash, randomBytes } from 'node:crypto'
import { createConnection } from 'node:net'
import type { Check, Gateway } from './types.ts'

const WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'

function encodeMaskedFrame(opcode: number, payload: Buffer, fin = true): Buffer {
    const mask = randomBytes(4)
    const finBit = fin ? 0x80 : 0
    let hdr: Buffer

    if (payload.length <= 125) {
        hdr = Buffer.alloc(6)
        hdr[0] = finBit | opcode
        hdr[1] = 0x80 | payload.length
        mask.copy(hdr, 2)
    } else if (payload.length <= 65535) {
        hdr = Buffer.alloc(8)
        hdr[0] = finBit | opcode
        hdr[1] = 0x80 | 126
        hdr.writeUInt16BE(payload.length, 2)
        mask.copy(hdr, 4)
    } else {
        hdr = Buffer.alloc(14)
        hdr[0] = finBit | opcode
        hdr[1] = 0x80 | 127
        hdr.writeBigUInt64BE(BigInt(payload.length), 2)
        mask.copy(hdr, 10)
    }

    const masked = Buffer.allocUnsafe(payload.length)

    for (let i = 0; i < payload.length; i += 1) {
        masked[i] = payload[i]! ^ mask[i & 3]!
    }

    return Buffer.concat([hdr, masked])
}

class WsClient {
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

    async readHttpHead(): Promise<string> {
        while (true) {
            const idx = this.buffer.indexOf('\r\n\r\n')

            if (idx !== -1) {
                const head = this.buffer.subarray(0, idx + 4).toString('utf8')
                this.buffer = this.buffer.subarray(idx + 4)

                return head
            }

            if (this.closed) throw new Error('Unexpected EOF reading HTTP upgrade head')

            await new Promise<void>(resolve => this.waiters.push(resolve))
        }
    }

    async readFrame(): Promise<{ fin: boolean; opcode: number; payload: Buffer }> {
        await this.ensure(2)

        const b0 = this.buffer[0]!
        const b1 = this.buffer[1]!
        const fin = (b0 & 0x80) !== 0
        const opcode = b0 & 0x0f
        const len7 = b1 & 0x7f
        let off = 2
        let plen = len7

        if (len7 === 126) {
            await this.ensure(4)
            plen = this.buffer.readUInt16BE(2)
            off = 4
        } else if (len7 === 127) {
            await this.ensure(10)
            plen = Number(this.buffer.readBigUInt64BE(2))
            off = 10
        }

        await this.ensure(off + plen)

        const payload = Buffer.from(this.buffer.subarray(off, off + plen))
        this.buffer = this.buffer.subarray(off + plen)

        return { fin, opcode, payload }
    }

    write(data: Buffer) {
        this.socket.write(data)
    }

    destroy() {
        this.socket.destroy()
    }
}

async function openWs(port: number, path: string): Promise<WsClient> {
    const socket = createConnection({ host: '127.0.0.1', port })

    await new Promise<void>((resolve, reject) => {
        socket.once('connect', resolve)
        socket.once('error', reject)
    })

    const key = randomBytes(16).toString('base64')
    const expectedAccept = createHash('sha1')
        .update(key + WS_GUID)
        .digest('base64')
    const client = new WsClient(socket)

    client.write(
        Buffer.from(
            `GET ${path} HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: ${key}\r\nSec-WebSocket-Version: 13\r\n\r\n`
        )
    )

    const head = await client.readHttpHead()

    assert.ok(head.startsWith('HTTP/1.1 101 Switching Protocols\r\n'), head)
    assert.ok(head.includes(`Sec-WebSocket-Accept: ${expectedAccept}\r\n`), head)

    return client
}

export default async function checkWebSocket(args: { gateway: Gateway; check: Check }) {
    const { gateway, check } = args

    await check('WebSocket rejects plain HTTP request with 426 Upgrade Required', async () => {
        const res = await gateway.request({ path: '/echo' })

        assert.equal(res.status, 426)
        assert.equal(res.headers.get('upgrade'), 'websocket')
    })

    await check('WebSocket /echo handles JSON text frames and 64 KB payloads', async () => {
        const ws = await openWs(gateway.port, '/echo')

        try {
            const sample = { message: 'hello ws 🌿', count: 42 }

            ws.write(encodeMaskedFrame(0x1, Buffer.from(JSON.stringify(sample))))

            const frame = await ws.readFrame()

            assert.equal(frame.opcode, 0x1)
            assert.deepEqual(JSON.parse(frame.payload.toString()), sample)

            const large = { message: 'x'.repeat(65536), count: 99 }

            ws.write(encodeMaskedFrame(0x1, Buffer.from(JSON.stringify(large))))

            const largeReply = await ws.readFrame()

            assert.equal(largeReply.opcode, 0x1)
            assert.deepEqual(JSON.parse(largeReply.payload.toString()), large)
        } finally {
            ws.destroy()
        }
    })

    await check('WebSocket handles fragmented message, interleaved Ping/Pong, and Close(1000)', async () => {
        const ws = await openWs(gateway.port, '/echo')

        try {
            const body = Buffer.from(JSON.stringify({ message: 'fragmented', count: 7 }))
            const split = Math.floor(body.length / 2)

            ws.write(encodeMaskedFrame(0x1, body.subarray(0, split), false))
            ws.write(encodeMaskedFrame(0x9, Buffer.from('hb'), true))

            const pong = await ws.readFrame()

            assert.equal(pong.opcode, 0xa)
            assert.equal(pong.payload.toString(), 'hb')

            ws.write(encodeMaskedFrame(0x0, body.subarray(split), true))

            const echoed = await ws.readFrame()

            assert.equal(echoed.opcode, 0x1)
            assert.deepEqual(JSON.parse(echoed.payload.toString()), { message: 'fragmented', count: 7 })

            const closeCode = Buffer.alloc(2)
            closeCode.writeUInt16BE(1000, 0)
            ws.write(encodeMaskedFrame(0x8, closeCode, true))

            const closeReply = await ws.readFrame()

            assert.equal(closeReply.opcode, 0x8)
            assert.equal(closeReply.payload.readUInt16BE(0), 1000)
        } finally {
            ws.destroy()
        }
    })

    await check('WebSocket /advance & /state share Gateway State across concurrent sessions', async () => {
        const writer = await openWs(gateway.port, '/advance')
        const reader = await openWs(gateway.port, '/state')

        try {
            writer.write(encodeMaskedFrame(0x1, Buffer.from('5')))

            const updated = await writer.readFrame()
            const parsed = JSON.parse(updated.payload.toString())

            assert.equal(parsed.value, 8)
            assert.deepEqual(parsed.history, [9])

            reader.write(encodeMaskedFrame(0x1, Buffer.alloc(0)))

            const snap = JSON.parse((await reader.readFrame()).payload.toString())

            assert.equal(snap.primary.value, 8)
            assert.deepEqual(snap.primary.history, [9])
        } finally {
            writer.destroy()
            reader.destroy()
        }
    })
}
