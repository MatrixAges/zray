import assert from 'node:assert/strict'
import { createSocket } from 'node:dgram'
import type { Check, Gateway } from './types.ts'

function openUdpSocket() {
    const sock = createSocket('udp4')
    const queue: Buffer[] = []
    const waiters: Array<() => void> = []

    sock.on('message', (msg: Buffer) => {
        queue.push(msg)
        const fn = waiters.shift()
        if (fn) fn()
    })

    return {
        send(port: number, data: Buffer) {
            return new Promise<void>((resolve, reject) => {
                sock.send(data, port, '127.0.0.1', err => (err ? reject(err) : resolve()))
            })
        },
        async recv(timeoutMs = 3000): Promise<Buffer> {
            if (queue.length > 0) return queue.shift()!

            return new Promise<Buffer>((resolve, reject) => {
                const timer = setTimeout(() => reject(new Error('UDP recv timeout')), timeoutMs)

                waiters.push(() => {
                    clearTimeout(timer)
                    resolve(queue.shift()!)
                })
            })
        },
        close() {
            return new Promise<void>(resolve => sock.close(() => resolve()))
        }
    }
}

export function buildKcpPacket(
    conv: number,
    cmd: number,
    frg: number,
    wnd: number,
    ts: number,
    sn: number,
    una: number,
    data: Buffer
): Buffer {
    const buf = Buffer.allocUnsafe(24 + data.length)

    buf.writeUInt32LE(conv, 0)
    buf[4] = cmd
    buf[5] = frg
    buf.writeUInt16LE(wnd, 6)
    buf.writeUInt32LE(ts, 8)
    buf.writeUInt32LE(sn, 12)
    buf.writeUInt32LE(una, 16)
    buf.writeUInt32LE(data.length, 20)
    data.copy(buf, 24)

    return buf
}

function parseKcpSegments(pkt: Buffer) {
    const out: Array<{ conv: number; cmd: number; frg: number; ts: number; sn: number; data: Buffer }> = []
    let pos = 0

    while (pos + 24 <= pkt.length) {
        const conv = pkt.readUInt32LE(pos)
        const cmd = pkt[pos + 4]
        const frg = pkt[pos + 5]
        const ts = pkt.readUInt32LE(pos + 8)
        const sn = pkt.readUInt32LE(pos + 12)
        const len = pkt.readUInt32LE(pos + 20)
        const data = Buffer.from(pkt.subarray(pos + 24, pos + 24 + len))

        out.push({ conv, cmd, frg, ts, sn, data })
        pos += 24 + len
    }

    return out
}

function encodeQuicVarInt(value: number): Buffer {
    if (value <= 63) return Buffer.from([value])

    if (value <= 16383) {
        const b = Buffer.allocUnsafe(2)
        b.writeUInt16BE(value | 0x4000, 0)

        return b
    }

    const b = Buffer.allocUnsafe(4)
    b.writeUInt32BE((value | 0x80000000) >>> 0, 0)

    return b
}

function decodeQuicVarInt(buf: Buffer, offset: number): { value: number; bytes: number } {
    const tag = buf[offset] >> 6
    const len = 1 << tag
    let v = buf[offset] & 0x3f

    for (let i = 1; i < len; i++) v = v * 256 + buf[offset + i]

    return { value: v, bytes: len }
}

export function buildQuicInitial(dcid: Buffer, scid: Buffer, pn: number, frames: Buffer): Buffer {
    const parts: Buffer[] = [
        Buffer.from([0xc3, 0, 0, 0, 1, dcid.length]),
        dcid,
        Buffer.from([scid.length]),
        scid,
        Buffer.from([0]),
        encodeQuicVarInt(4 + frames.length),
        Buffer.allocUnsafe(4)
    ]

    parts[parts.length - 1].writeUInt32BE(pn, 0)
    parts.push(frames)

    return Buffer.concat(parts)
}

function buildQuicShort(dcid: Buffer, pn: number, frames: Buffer): Buffer {
    const hdr = Buffer.allocUnsafe(1 + dcid.length + 4)

    hdr[0] = 0x43
    dcid.copy(hdr, 1)
    hdr.writeUInt32BE(pn, 1 + dcid.length)

    return Buffer.concat([hdr, frames])
}

function encodeQuicStreamFrame(streamId: number, offset: number, fin: boolean, payload: Buffer): Buffer {
    let ft = 0x0a

    if (offset > 0) ft |= 0x04
    if (fin) ft |= 0x01

    const parts = [Buffer.from([ft]), encodeQuicVarInt(streamId)]

    if (offset > 0) parts.push(encodeQuicVarInt(offset))

    parts.push(encodeQuicVarInt(payload.length), payload)

    return Buffer.concat(parts)
}

function encodeQuicDatagramFrame(payload: Buffer): Buffer {
    return Buffer.concat([Buffer.from([0x31]), encodeQuicVarInt(payload.length), payload])
}

async function kcpRoundtrip(port: number, conv: number, payload: Buffer): Promise<Buffer> {
    const client = openUdpSocket()

    try {
        const mss = 1400 - 24
        const count = payload.length <= mss ? 1 : Math.ceil(payload.length / mss)

        for (let i = 0; i < count; i++) {
            const slice = payload.subarray(i * mss, Math.min((i + 1) * mss, payload.length))
            const pkt = buildKcpPacket(conv, 81, count - 1 - i, 128, 100, i, 0, slice)
            await client.send(port, pkt)
        }

        const chunks = new Map<number, Buffer>()
        let totalFrags: number | null = null

        while (totalFrags === null || chunks.size < totalFrags) {
            const pkt = await client.recv()

            for (const seg of parseKcpSegments(pkt)) {
                if (seg.conv === conv && seg.cmd === 81) {
                    if (seg.frg === 0) totalFrags = seg.sn + 1

                    if (!chunks.has(seg.sn)) chunks.set(seg.sn, seg.data)

                    await client.send(port, buildKcpPacket(conv, 82, 0, 128, seg.ts, seg.sn, 0, Buffer.alloc(0)))
                }
            }
        }

        const ordered: Buffer[] = []

        for (let i = 0; i < totalFrags; i++) ordered.push(chunks.get(i)!)

        return Buffer.concat(ordered)
    } finally {
        await client.close()
    }
}

export async function checkUdp(args: { gateway: Gateway; check: Check }) {
    const { gateway, check } = args

    await check('UDP Gateway routes /echo, /void, /missing, and shared State', async () => {
        const c1 = openUdpSocket()
        const c2 = openUdpSocket()

        try {
            const msg = { message: 'udp datagram ⚡', count: 14 }
            await c1.send(gateway.port, Buffer.from(`/echo\n${JSON.stringify(msg)}`))
            assert.deepEqual(JSON.parse((await c1.recv()).toString()), msg)

            await c1.send(gateway.port, Buffer.from('/void\n'))
            assert.equal(JSON.parse((await c1.recv()).toString()), 7)

            await c1.send(gateway.port, Buffer.from('/missing\n'))
            assert.equal((await c1.recv()).toString(), 'not found')

            await c1.send(gateway.port, Buffer.from('/advance\n4'))
            const adv = JSON.parse((await c1.recv()).toString())
            assert.equal(adv.value, 7)
            assert.deepEqual(adv.history, [9])

            await c2.send(gateway.port, Buffer.from('/state\n'))
            const st = JSON.parse((await c2.recv()).toString())
            assert.equal(st.primary.value, 7)
            assert.deepEqual(st.primary.history, [9])
        } finally {
            await c1.close()
            await c2.close()
        }
    })
}

export async function checkKcp(args: { gateway: Gateway; check: Check }) {
    const { gateway, check } = args

    await check('KCP Gateway delivers reliable /echo, 32 KB multi-segment payload, and shared State', async () => {
        const msg = { message: 'kcp realtime 🚀', count: 22 }
        const r1 = await kcpRoundtrip(gateway.port, 0x1001, Buffer.from(`/echo\n${JSON.stringify(msg)}`))
        assert.deepEqual(JSON.parse(r1.toString()), msg)

        const large = { message: 'K'.repeat(32768), count: 88 }
        const r2 = await kcpRoundtrip(gateway.port, 0x1002, Buffer.from(`/echo\n${JSON.stringify(large)}`))
        assert.deepEqual(JSON.parse(r2.toString()), large)

        const adv = await kcpRoundtrip(gateway.port, 0x1003, Buffer.from('/advance\n4'))
        assert.equal(JSON.parse(adv.toString()).value, 7)

        const st = await kcpRoundtrip(gateway.port, 0x1004, Buffer.from('/state\n'))
        assert.equal(JSON.parse(st.toString()).primary.value, 7)
    })
}

export async function checkQuic(args: { gateway: Gateway; check: Check }) {
    const { gateway, check } = args

    await check(
        'QUIC Gateway handles handshake, multiplexed STREAMs, RFC 9221 DATAGRAM, and shared State',
        async () => {
            const sock = openUdpSocket()

            try {
                const cliCid = Buffer.from('nodecli1')
                const initCid = Buffer.from('initcid1')
                await sock.send(gateway.port, buildQuicInitial(initCid, cliCid, 1, Buffer.from([0x01])))

                const hs = await sock.recv()
                assert.ok((hs[0] & 0x80) !== 0)
                const dlen = hs[5]
                const slen = hs[6 + dlen]
                const srvCid = Buffer.from(hs.subarray(7 + dlen, 7 + dlen + slen))

                const msg = { message: 'quic stream & dgram 🌐', count: 55 }
                const streamReq = Buffer.concat([
                    encodeQuicStreamFrame(0, 0, true, Buffer.from(`/echo\n${JSON.stringify(msg)}`)),
                    encodeQuicStreamFrame(4, 0, true, Buffer.from('/void\n')),
                    encodeQuicDatagramFrame(Buffer.from(`/echo\n${JSON.stringify(msg)}`))
                ])

                await sock.send(gateway.port, buildQuicShort(srvCid, 2, streamReq))

                let gotDgram = false
                let gotS0 = false
                let gotS4 = false

                while (!gotDgram || !gotS0 || !gotS4) {
                    const pkt = await sock.recv()
                    const body = pkt.subarray(1 + cliCid.length + 4)
                    const ft = body[0]

                    if (ft === 0x31) {
                        const dv = decodeQuicVarInt(body, 1)
                        const rep = JSON.parse(body.subarray(1 + dv.bytes, 1 + dv.bytes + dv.value).toString())
                        assert.deepEqual(rep, msg)
                        gotDgram = true
                    } else if (ft >= 0x08 && ft <= 0x0f) {
                        let pos = 1
                        const sid = decodeQuicVarInt(body, pos)
                        pos += sid.bytes
                        if ((ft & 0x04) !== 0) pos += decodeQuicVarInt(body, pos).bytes
                        const lv = decodeQuicVarInt(body, pos)
                        pos += lv.bytes
                        const payload = JSON.parse(body.subarray(pos, pos + lv.value).toString())

                        if (sid.value === 0) {
                            assert.deepEqual(payload, msg)
                            gotS0 = true
                        } else if (sid.value === 4) {
                            assert.equal(payload, 7)
                            gotS4 = true
                        }
                    }
                }

                await sock.send(
                    gateway.port,
                    buildQuicShort(srvCid, 3, encodeQuicDatagramFrame(Buffer.from('/advance\n4')))
                )
                const advPkt = await sock.recv()
                const advBody = advPkt.subarray(1 + cliCid.length + 4)
                const advDv = decodeQuicVarInt(advBody, 1)
                assert.equal(
                    JSON.parse(advBody.subarray(1 + advDv.bytes, 1 + advDv.bytes + advDv.value).toString()).value,
                    7
                )

                await sock.send(
                    gateway.port,
                    buildQuicShort(srvCid, 4, encodeQuicDatagramFrame(Buffer.from('/state\n')))
                )
                const stPkt = await sock.recv()
                const stBody = stPkt.subarray(1 + cliCid.length + 4)
                const stDv = decodeQuicVarInt(stBody, 1)
                assert.equal(
                    JSON.parse(stBody.subarray(1 + stDv.bytes, 1 + stDv.bytes + stDv.value).toString()).primary.value,
                    7
                )
            } finally {
                await sock.close()
            }
        }
    )
}
