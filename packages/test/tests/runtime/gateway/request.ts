import { createConnection } from 'node:net'
import assert from 'node:assert/strict'

export type Response = {
    status: number
    headers: Map<string, string>
    body: Buffer
    interim: Array<number>
    raw: Buffer
}

export default async function exchange(args: {
    port: number
    wire: Buffer
    head?: boolean
    continue_body?: Buffer
}): Promise<Response> {
    const { port, wire, head = false, continue_body } = args
    const raw = await new Promise<Buffer>((resolve, reject) => {
        const socket = createConnection({ host: '127.0.0.1', port })
        const chunks: Array<Buffer> = []
        let continued = false
        const timer = setTimeout(() => {
            socket.destroy()
            reject(new Error('Gateway request timed out'))
        }, 10_000)

        socket.on('connect', () => (continue_body ? socket.write(wire) : socket.end(wire)))
        socket.on('data', (data: Buffer) => {
            chunks.push(data)

            if (continue_body && !continued && Buffer.concat(chunks).includes('100 Continue\r\n\r\n')) {
                continued = true
                socket.end(continue_body)
            }
        })
        socket.on('error', (error: NodeJS.ErrnoException) => {
            clearTimeout(timer)

            if (error.code !== 'ECONNRESET') reject(error)
        })
        socket.on('close', () => {
            clearTimeout(timer)
            resolve(Buffer.concat(chunks))
        })
    })
    const interim: Array<number> = []
    let offset = 0

    while (true) {
        const boundary = raw.indexOf('\r\n\r\n', offset)

        assert.ok(boundary >= 0, raw.toString())

        const lines = raw.subarray(offset, boundary).toString('latin1').split('\r\n')
        const status = Number(lines[0].split(' ')[1])
        const headers = new Map(
            lines.slice(1).map(line => {
                const colon = line.indexOf(':')

                return [line.slice(0, colon).toLowerCase(), line.slice(colon + 1).trim()] as const
            })
        )

        offset = boundary + 4

        if (status >= 100 && status < 200) {
            interim.push(status)

            continue
        }

        const raw_body = raw.subarray(offset)

        if (head) {
            assert.equal(raw_body.length, 0)
            return { status, headers, body: raw_body, interim, raw }
        }

        const te = headers.get('transfer-encoding')?.toLowerCase()

        if (te === 'chunked') {
            const parts: Array<Buffer> = []
            let pos = 0

            while (true) {
                const line_end = raw_body.indexOf('\r\n', pos)

                assert.ok(line_end >= 0, raw.toString())

                const size = parseInt(raw_body.subarray(pos, line_end).toString('ascii').split(';')[0].trim(), 16)

                assert.ok(!Number.isNaN(size), raw.toString())
                pos = line_end + 2

                if (size === 0) break

                parts.push(raw_body.subarray(pos, pos + size))
                pos += size + 2
            }

            return { status, headers, body: Buffer.concat(parts), interim, raw }
        }

        const content_length = Number(headers.get('content-length'))

        assert.ok(!Number.isNaN(content_length), raw.toString())
        assert.ok(raw_body.length >= content_length, raw.toString())

        const body = raw_body.subarray(0, content_length)
        const trailing = raw_body.subarray(content_length)

        if (trailing.length > 0) {
            assert.equal(trailing.subarray(0, 9).toString('latin1'), 'HTTP/1.1 ', raw.toString())
        }

        return { status, headers, body, interim, raw }
    }
}
