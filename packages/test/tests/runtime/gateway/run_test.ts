import assert from 'node:assert/strict'
import { createConnection } from 'node:net'
import { resolve } from 'node:path'
import createApplication from './application.ts'
import checkRouting from './routing.ts'
import checkState from './state.ts'
import checkBody from './body.ts'
import checkConcurrency from './concurrency.ts'
import checkWebSocket from './websocket.ts'
import checkTcp from './tcp.ts'
import checkMqtt from './mqtt.ts'
import checkGrpc from './grpc.ts'
import { buildKcpPacket, buildQuicInitial, checkKcp, checkQuic, checkUdp } from './datagram.ts'

const application = createApplication({
    compiler: resolve(process.argv[2]),
    source: resolve(process.argv[3]),
    optimize: process.argv[4]
})
let gateway: Awaited<ReturnType<typeof application.start>> | undefined

let checks = 0

async function check(name: string, body: () => Promise<void>) {
    await body()
    checks += 1
    console.log(`ok ${checks}: ${name}`)
}

try {
    gateway = await application.start()
    await checkRouting({ gateway, check })
    await checkState({ gateway, check })
    await checkBody({ gateway, check })
    await checkConcurrency({ gateway, check })
    assert.ok(gateway.stderr().includes('InvalidEnvironmentKey'))
    assert.ok(gateway.stderr().includes('IndexOutOfBounds'))
    assert.equal(gateway.stdout(), '')
    await gateway.stop()
    gateway = await application.start('empty.gateway.rx')

    for (const path of ['/', '/missing']) {
        await check(`empty Gateway responds 404 at ${path}`, async () => {
            const response = await gateway!.request({ path })

            assert.equal(response.status, 404)
        })
    }

    await check('empty Gateway rejects malformed headers before route lookup', async () => {
        const response = await gateway!.raw({
            wire: Buffer.from('GET /missing HTTP/1.1\r\nHost: local\r\nBrokenHeader\r\n\r\n')
        })

        assert.equal(response.status, 400)
    })

    await gateway.stop()
    gateway = await application.start('zero.gateway.rx')

    await check('zero body limit accepts empty void request', async () => {
        const response = await gateway!.request({ path: '/' })

        assert.equal(response.status, 200)
        assert.equal(response.body.toString(), '7')
    })

    await check('zero body limit rejects one declared byte', async () => {
        const response = await gateway!.request({ path: '/', body: 'x' })

        assert.equal(response.status, 413)
    })

    await check('zero body limit rejects one chunked byte', async () => {
        const response = await gateway!.raw({
            wire: Buffer.from('POST / HTTP/1.1\r\nHost: local\r\nTransfer-Encoding: chunked\r\n\r\n1\r\nx\r\n0\r\n\r\n')
        })

        assert.equal(response.status, 413)
    })

    await gateway.stop()
    gateway = await application.start()

    await check('new server process starts from Store initializers', async () => {
        const response = await gateway!.request({ path: '/state' })

        assert.equal(response.status, 200)
        assert.deepEqual(JSON.parse(response.body.toString()), {
            primary: { value: 3, history: [8], label: 'seed' },
            secondary: { value: 100, history: [80], label: 'other' }
        })
    })

    await gateway.stop()
    gateway = await application.start('ws.gateway.rx')
    await checkWebSocket({ gateway, check })

    await gateway.stop()
    gateway = await application.start('tcp.gateway.rx')
    await checkTcp({ gateway, check })

    await gateway.stop()
    gateway = await application.start('mqtt.gateway.rx')
    await checkMqtt({ gateway, check })

    await gateway.stop()
    gateway = await application.start('grpc.gateway.rx')
    await checkGrpc({ gateway, check })

    await gateway.stop()
    gateway = await application.start('udp.gateway.rx', { udpProbe: Buffer.from('/void\n') })
    await checkUdp({ gateway, check })

    await gateway.stop()
    gateway = await application.start('kcp.gateway.rx', {
        udpProbe: buildKcpPacket(0x7777, 83, 0, 128, 0, 0, 0, Buffer.alloc(0))
    })
    await checkKcp({ gateway, check })

    await gateway.stop()
    gateway = await application.start('quic.gateway.rx', {
        udpProbe: buildQuicInitial(Buffer.from('initcid0'), Buffer.from('probeci0'), 1, Buffer.from([0x01]))
    })
    await checkQuic({ gateway, check })

    await gateway.stop()
    gateway = await application.start('pqc_envelope.gateway.rx')
    await check('compiled Gateway security="pqc_envelope" rejects plaintext with 426 ZPQE alert', async () => {
        const response = await gateway!.request({ method: 'POST', path: '/echo', body: 'plaintext' })

        assert.equal(response.status, 426)
        assert.equal(response.body.subarray(0, 4).toString(), 'ZPQE')
    })

    await gateway.stop()
    gateway = await application.start('tls_pqc_hybrid.gateway.rx')
    await check('compiled Gateway security="tls_pqc_hybrid" rejects plaintext HTTP with TLS fatal alert', async () => {
        const wire = await new Promise<Buffer>((resolveAlert, rejectAlert) => {
            const chunks: Buffer[] = []
            const socket = createConnection({ host: '127.0.0.1', port: gateway!.port }, () => {
                socket.write('GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n')
            })

            socket.on('data', (chunk: Buffer) => chunks.push(chunk))
            socket.on('end', () => resolveAlert(Buffer.concat(chunks)))
            socket.on('error', rejectAlert)
        })

        assert.deepEqual(Array.from(wire), [0x15, 0x03, 0x03, 0x00, 0x02, 0x02, 0x0a])
    })

    console.log(`Gateway applications: ${checks} checks passed`)
} finally {
    await gateway?.stop()
    application.close()
}
