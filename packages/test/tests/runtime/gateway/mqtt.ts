import assert from 'node:assert/strict'
import { createConnection } from 'node:net'
import type { Check, Gateway } from './types.ts'

function encodeVarInt(value: number): Buffer {
    const out: number[] = []
    let v = value

    do {
        let b = v % 128
        v = Math.floor(v / 128)
        if (v > 0) b |= 0x80
        out.push(b)
    } while (v > 0)

    return Buffer.from(out)
}

function decodeVarInt(buf: Buffer, offset: number): { value: number; bytes: number } | null {
    let multiplier = 1
    let value = 0

    for (let i = 0; i < 4; i++) {
        if (offset + i >= buf.length) return null

        const b = buf[offset + i]
        value += (b & 0x7f) * multiplier

        if ((b & 0x80) === 0) {
            return { value, bytes: i + 1 }
        }

        multiplier *= 128
    }

    throw new Error('Invalid MQTT variable-byte integer')
}

function utf8Field(s: string): Buffer {
    const raw = Buffer.from(s, 'utf8')
    const out = Buffer.allocUnsafe(2 + raw.length)

    out.writeUInt16BE(raw.length, 0)
    raw.copy(out, 2)

    return out
}

function packet(firstByte: number, body: Buffer): Buffer {
    return Buffer.concat([Buffer.from([firstByte]), encodeVarInt(body.length), body])
}

function encodeConnect(version: 4 | 5, clientId: string): Buffer {
    const parts: Buffer[] = [utf8Field('MQTT'), Buffer.from([version, 0x02, 0x00, 60])]

    if (version === 5) parts.push(Buffer.from([0x00]))

    parts.push(utf8Field(clientId))

    return packet(0x10, Buffer.concat(parts))
}

function encodePublish(
    version: 4 | 5,
    topic: string,
    payload: Buffer,
    qos: 0 | 1 = 0,
    packetId = 0,
    responseTopic?: string
): Buffer {
    const parts: Buffer[] = [utf8Field(topic)]

    if (qos > 0) {
        const pid = Buffer.allocUnsafe(2)
        pid.writeUInt16BE(packetId, 0)
        parts.push(pid)
    }

    if (version === 5) {
        if (responseTopic !== undefined) {
            const prop = Buffer.concat([Buffer.from([0x08]), utf8Field(responseTopic)])
            parts.push(encodeVarInt(prop.length), prop)
        } else {
            parts.push(Buffer.from([0x00]))
        }
    }

    parts.push(payload)

    return packet(0x30 | (qos << 1), Buffer.concat(parts))
}

function encodeSubscribe(version: 4 | 5, packetId: number, filter: string, qos: 0 | 1 | 2): Buffer {
    const pid = Buffer.allocUnsafe(2)
    pid.writeUInt16BE(packetId, 0)

    const parts: Buffer[] = [pid]

    if (version === 5) parts.push(Buffer.from([0x00]))

    parts.push(utf8Field(filter), Buffer.from([qos]))

    return packet(0x82, Buffer.concat(parts))
}

function encodeUnsubscribe(version: 4 | 5, packetId: number, filter: string): Buffer {
    const pid = Buffer.allocUnsafe(2)
    pid.writeUInt16BE(packetId, 0)

    const parts: Buffer[] = [pid]

    if (version === 5) parts.push(Buffer.from([0x00]))

    parts.push(utf8Field(filter))

    return packet(0xa2, Buffer.concat(parts))
}

interface MqttPacket {
    type: number
    flags: number
    body: Buffer
}

class MqttClient {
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

    private async waitData(): Promise<void> {
        if (this.closed) throw new Error(`Unexpected MQTT EOF with ${this.buffer.length} buffered bytes`)

        await new Promise<void>(resolve => this.waiters.push(resolve))
    }

    async readPacket(): Promise<MqttPacket> {
        while (true) {
            if (this.buffer.length >= 2) {
                const decoded = decodeVarInt(this.buffer, 1)

                if (decoded) {
                    const total = 1 + decoded.bytes + decoded.value

                    if (this.buffer.length >= total) {
                        const first = this.buffer[0]
                        const body = Buffer.from(this.buffer.subarray(1 + decoded.bytes, total))
                        this.buffer = this.buffer.subarray(total)

                        return {
                            type: first >> 4,
                            flags: first & 0x0f,
                            body
                        }
                    }
                }
            }

            await this.waitData()
        }
    }

    async readPublish(version: 4 | 5): Promise<{ topic: string; payload: Buffer }> {
        const pkt = await this.readPacket()

        assert.equal(pkt.type, 3)

        const topicLen = pkt.body.readUInt16BE(0)
        const topic = pkt.body.subarray(2, 2 + topicLen).toString('utf8')
        let pos = 2 + topicLen
        const qos = (pkt.flags >> 1) & 0x03

        if (qos > 0) pos += 2

        if (version === 5) {
            const props = decodeVarInt(pkt.body, pos)
            assert.ok(props)
            pos += props.bytes + props.value
        }

        return {
            topic,
            payload: Buffer.from(pkt.body.subarray(pos))
        }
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

async function connectMqtt(port: number, version: 4 | 5, clientId: string): Promise<MqttClient> {
    const socket = createConnection({ host: '127.0.0.1', port })

    await new Promise<void>((resolve, reject) => {
        socket.once('connect', resolve)
        socket.once('error', reject)
    })

    const client = new MqttClient(socket)

    client.write(encodeConnect(version, clientId))

    const ack = await client.readPacket()

    assert.equal(ack.type, 2)
    assert.deepEqual(ack.body, Buffer.from(version === 5 ? [0x00, 0x00, 0x00] : [0x00, 0x00]))

    return client
}

export default async function checkMqtt(args: { gateway: Gateway; check: Check }) {
    const { gateway, check } = args

    await check('MQTT 3.1.1 Gateway handles SUBSCRIBE, PING, QoS 0/1 routes, and 64 KB payloads', async () => {
        const client = await connectMqtt(gateway.port, 4, 'e2e-mqtt-311')

        try {
            client.write(encodeSubscribe(4, 1, 'echo/#', 2))

            const suback = await client.readPacket()
            assert.equal(suback.type, 9)
            assert.deepEqual(suback.body, Buffer.from([0x00, 0x01, 0x01]))

            client.write(Buffer.from([0xc0, 0x00]))

            const pingresp = await client.readPacket()
            assert.equal(pingresp.type, 13)
            assert.equal(pingresp.body.length, 0)

            const small = { message: 'mqtt 3.1.1 hello', count: 5 }
            const large = { message: 'Q'.repeat(65536), count: 88 }

            client.write(
                Buffer.concat([
                    encodePublish(4, '/echo', Buffer.from(JSON.stringify(small))),
                    encodePublish(4, 'void', Buffer.alloc(0), 1, 11),
                    encodePublish(4, '/echo', Buffer.from(JSON.stringify(large))),
                    encodePublish(4, '/missing', Buffer.alloc(0))
                ])
            )

            const r1 = await client.readPublish(4)
            assert.equal(r1.topic, '/echo')
            assert.deepEqual(JSON.parse(r1.payload.toString()), small)

            const puback = await client.readPacket()
            assert.equal(puback.type, 4)
            assert.deepEqual(puback.body, Buffer.from([0x00, 11]))

            const r2 = await client.readPublish(4)
            assert.equal(r2.topic, 'void')
            assert.equal(JSON.parse(r2.payload.toString()), 7)

            const r3 = await client.readPublish(4)
            assert.equal(r3.topic, '/echo')
            assert.deepEqual(JSON.parse(r3.payload.toString()), large)

            const r4 = await client.readPublish(4)
            assert.equal(r4.topic, '/missing')
            assert.equal(r4.payload.toString(), 'not found')

            client.write(encodeUnsubscribe(4, 2, 'echo/#'))
            const unsuback = await client.readPacket()
            assert.equal(unsuback.type, 11)
            assert.deepEqual(unsuback.body, Buffer.from([0x00, 0x02]))

            client.write(Buffer.from([0xe0, 0x00]))
            assert.equal(await client.waitClosed(), true)
        } finally {
            client.destroy()
        }
    })

    await check('MQTT 5.0 Gateway honors Response Topic and shares State across sessions', async () => {
        const c1 = await connectMqtt(gateway.port, 5, 'e2e-mqtt-50-a')

        try {
            const payload = { message: 'mqtt5 request-reply', count: 19 }
            c1.write(encodePublish(5, '/echo', Buffer.from(JSON.stringify(payload)), 1, 21, 'reply/v5'))

            const puback = await c1.readPacket()
            assert.equal(puback.type, 4)
            assert.deepEqual(puback.body, Buffer.from([0x00, 21]))

            const reply = await c1.readPublish(5)
            assert.equal(reply.topic, 'reply/v5')
            assert.deepEqual(JSON.parse(reply.payload.toString()), payload)

            c1.write(encodePublish(5, '/advance', Buffer.from('4')))
            const adv = await c1.readPublish(5)
            assert.deepEqual(JSON.parse(adv.payload.toString()), {
                value: 7,
                history: [9],
                label: 'seed'
            })

            c1.write(Buffer.from([0xe0, 0x00]))
            assert.equal(await c1.waitClosed(), true)
        } finally {
            c1.destroy()
        }

        const c2 = await connectMqtt(gateway.port, 5, 'e2e-mqtt-50-b')

        try {
            c2.write(encodePublish(5, '/state', Buffer.alloc(0)))
            const stateReply = await c2.readPublish(5)
            assert.deepEqual(JSON.parse(stateReply.payload.toString()), {
                primary: { value: 7, history: [9], label: 'seed' },
                secondary: { value: 100, history: [80], label: 'other' }
            })

            c2.write(Buffer.from([0xe0, 0x00]))
            assert.equal(await c2.waitClosed(), true)
        } finally {
            c2.destroy()
        }
    })
}
