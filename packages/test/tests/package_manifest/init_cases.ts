type Case = { name: string; args: Array<string>; expected?: Record<string, unknown>; diagnostic?: string | RegExp }
const bad_entry = 'entry must be a package-relative .rx file path; use exports for .zx library modules'
const usage = /^error: .+\nusage: zxc pkg init \[options\] <name>\n$/
const cases: Array<Case> = [
    { name: 'default version', args: ['sample'], expected: { name: 'sample', version: '0.1.0' } },
    { name: 'scoped name', args: ['~scope/sample'], expected: { name: '~scope/sample', version: '0.1.0' } },
    {
        name: 'all options',
        args: ['sample', '--version', '1.2.3-alpha.2+build', '--entry', 'src/main.gateway.rx', '--private'],
        expected: { name: 'sample', version: '1.2.3-alpha.2+build', entry: 'src/main.gateway.rx', private: true }
    },
    {
        name: 'reordered options',
        args: ['sample', '--private', '--entry', 'main.rx', '--version', '0.0.0'],
        expected: { name: 'sample', version: '0.0.0', entry: 'main.rx', private: true }
    },
    {
        name: 'yaml punctuation in entry',
        args: ['sample', '--entry', 'src/a #b"c.rx'],
        expected: { name: 'sample', version: '0.1.0', entry: 'src/a #b"c.rx' }
    }
]

for (const args of [
    [],
    ['sample', '--unknown'],
    ['sample', 'extra'],
    ['sample', '--version'],
    ['sample', '--entry'],
    ['sample', '--private', '--private'],
    ['sample', '--version', '1.0.0', '--version', '2.0.0'],
    ['sample', '--entry', 'a.rx', '--entry', 'b.rx']
]) {
    cases.push({ name: `invalid arguments ${JSON.stringify(args)}`, args, diagnostic: usage })
}

for (const [args, message] of [
    [['BadName'], 'invalid package name; use lowercase name or ~scope/name'],
    [['~scope'], 'invalid package name; use lowercase name or ~scope/name'],
    [['@scope/sample'], 'invalid package name; use lowercase name or ~scope/name'],
    [[''], 'empty strings and NUL are not allowed in this field'],
    [['sample', '--version', 'latest'], 'version must be a semantic version'],
    [['sample', '--version', '01.2.3'], 'version must be a semantic version'],
    [['sample', '--entry', '../outside.rx'], bad_entry],
    [['sample', '--entry', '/absolute.rx'], bad_entry],
    [['sample', '--entry', 'src/a:b.rx'], bad_entry],
    [['sample', '--entry', 'main.zx'], bad_entry],
    [['sample', '--entry', 'main.ts'], bad_entry]
] as Array<[Array<string>, string]>) {
    cases.push({ name: `invalid manifest ${JSON.stringify(args)}`, args, diagnostic: `pkg.yaml: ${message}\n` })
}

export default cases
