export type Case = {
    name: string
    source: string
    expected?: Record<string, unknown>
    diagnostic?: { message: string; line: number; column: number }
}

const base = 'name: sample\nversion: 1.0.0\n'
const bad_entry = 'entry must be a package-relative .rx file path; use exports for .zx library modules'
const cases: Array<Case> = [
    { name: 'minimal', source: base, expected: { name: 'sample', version: '1.0.0', entry: null, private: false } },
    {
        name: 'scoped prerelease',
        source: 'name: "~scope/sample"\nversion: 1.2.3-alpha.1+build\n',
        expected: { name: '~scope/sample', version: '1.2.3-alpha.1+build' }
    },
    { name: 'private boolean', source: base + 'private: true\n', expected: { private: true } },
    {
        name: 'entry with spaces',
        source: base + 'entry: source folder/main.rx\n',
        expected: { entry: 'source folder/main.rx' }
    },
    {
        name: 'dependency groups',
        source: base + 'dependencies:\n  other: "^1.0.0"\ndev_dependencies:\n  tooling: workspace:*\n',
        expected: {
            dependencies: [{ name: 'other', requirement: '^1.0.0' }],
            dev_dependencies: [{ name: 'tooling', requirement: 'workspace:*' }]
        }
    },
    {
        name: 'dependency permissions and transitive grants',
        source:
            base +
            `dependencies:
  http_client: { version: "^1.0.0", caps: [http, time], allow_ffi: false }
  other: "^2.0.0"
dev_dependencies:
  tools: { version: "^1.0.0", allow_ffi: true }
grants:
  - { via: [http_client, tls_transport], caps: [fs, random], allow_ffi: false }
  - { via: [tools, native_codec], allow_ffi: true }
`,
        expected: {
            dependencies: [
                { name: 'http_client', requirement: '^1.0.0', caps: ['http', 'time'], allow_ffi: false },
                { name: 'other', requirement: '^2.0.0' }
            ],
            dev_dependencies: [{ name: 'tools', requirement: '^1.0.0', allow_ffi: true }],
            grants: [
                { via: ['http_client', 'tls_transport'], caps: ['fs', 'random'], allow_ffi: false },
                { via: ['tools', 'native_codec'], caps: [], allow_ffi: true }
            ]
        }
    },
    {
        name: 'unknown dependency capability',
        source: base + 'dependencies:\n  reader:\n    version: "^1.0.0"\n    caps: [network]\n',
        diagnostic: { message: 'unknown capability', line: 6, column: 12 }
    },
    {
        name: 'unknown grant capability',
        source: base + 'grants:\n  - via: [client, reader]\n    caps: [network]\n',
        diagnostic: { message: 'unknown capability', line: 5, column: 12 }
    },
    {
        name: 'dependency without version',
        source: base + 'dependencies:\n  reader: { caps: [fs] }\n',
        diagnostic: { message: 'dependency requires version', line: 4, column: 11 }
    },
    {
        name: 'unknown dependency field',
        source: base + 'dependencies:\n  reader:\n    version: "^1.0.0"\n    mystery: true\n',
        diagnostic: { message: 'unknown dependency field', line: 6, column: 5 }
    },
    {
        name: 'empty grant chain',
        source: base + 'grants:\n  - { via: [], caps: [fs] }\n',
        diagnostic: { message: 'grant requires a non-empty via package chain', line: 4, column: 5 }
    },
    {
        name: 'unknown grant field',
        source: base + 'grants:\n  - via: [client, reader]\n    mystery: true\n',
        diagnostic: { message: 'unknown grant field', line: 5, column: 5 }
    },
    {
        name: 'workspace patterns',
        source: base + 'workspace:\n  packages:\n    - packages/*\n    - "!packages/ignored"\n',
        expected: { workspace: { packages: ['packages/*', '!packages/ignored'] } }
    },
    {
        name: 'lint no_comments true',
        source: base + 'lint:\n  no_comments: true\n',
        expected: { lint: { no_comments: true } }
    },
    {
        name: 'lint no_comments false',
        source: base + 'lint:\n  no_comments: false\n',
        expected: { lint: { no_comments: false } }
    },
    {
        name: 'unknown lint field',
        source: base + 'lint:\n  mystery: true\n',
        diagnostic: { message: 'unknown lint field', line: 4, column: 3 }
    },
    {
        name: 'nonboolean lint no_comments',
        source: base + 'lint:\n  no_comments: yes\n',
        diagnostic: { message: 'expected true or false', line: 4, column: 16 }
    },
    {
        name: 'lint scalar',
        source: base + 'lint: true\n',
        diagnostic: { message: 'expected a YAML mapping', line: 3, column: 7 }
    },
    {
        name: 'root sequence',
        source: '- sample\n',
        diagnostic: { message: 'expected a YAML mapping', line: 1, column: 1 }
    },
    {
        name: 'duplicate key',
        source: base + 'name: other\n',
        diagnostic: { message: 'duplicate YAML mapping key', line: 3, column: 1 }
    },
    {
        name: 'missing name',
        source: 'version: 1.0.0\n',
        diagnostic: { message: 'pkg.yaml requires name', line: 1, column: 1 }
    },
    {
        name: 'missing version',
        source: 'name: sample\n',
        diagnostic: { message: 'pkg.yaml requires version', line: 1, column: 1 }
    },
    {
        name: 'uppercase name',
        source: 'name: Sample\nversion: 1.0.0\n',
        diagnostic: { message: 'invalid package name; use lowercase name or ~scope/name', line: 1, column: 7 }
    },
    {
        name: 'invalid version',
        source: 'name: sample\nversion: latest\n',
        diagnostic: { message: 'version must be a semantic version', line: 2, column: 10 }
    },
    {
        name: 'empty name',
        source: 'name: ""\nversion: 1.0.0\n',
        diagnostic: { message: 'empty strings and NUL are not allowed in this field', line: 1, column: 7 }
    },
    {
        name: 'NUL name',
        source: 'name: "bad\\0name"\nversion: 1.0.0\n',
        diagnostic: { message: 'empty strings and NUL are not allowed in this field', line: 1, column: 7 }
    },
    {
        name: 'unknown field',
        source: base + 'mystery: true\n',
        diagnostic: { message: 'unknown pkg.yaml field', line: 3, column: 1 }
    },
    {
        name: 'quoted boolean',
        source: base + 'private: "true"\n',
        diagnostic: { message: 'expected an unquoted boolean', line: 3, column: 10 }
    },
    {
        name: 'nonboolean private',
        source: base + 'private: yes\n',
        diagnostic: { message: 'expected true or false', line: 3, column: 10 }
    },
    {
        name: 'parent entry',
        source: base + 'entry: ../main.rx\n',
        diagnostic: { message: bad_entry, line: 3, column: 8 }
    },
    {
        name: 'absolute entry',
        source: base + 'entry: /main.rx\n',
        diagnostic: { message: bad_entry, line: 3, column: 8 }
    },
    {
        name: 'ZX library entry',
        source: base + 'entry: main.zx\n',
        diagnostic: { message: bad_entry, line: 3, column: 8 }
    },
    {
        name: 'wrong entry extension',
        source: base + 'entry: main.js\n',
        diagnostic: { message: bad_entry, line: 3, column: 8 }
    },
    {
        name: 'dependency sequence',
        source: base + 'dependencies: []\n',
        diagnostic: { message: 'expected a YAML mapping', line: 3, column: 15 }
    },
    {
        name: 'unknown workspace field',
        source: base + 'workspace:\n  other: []\n',
        diagnostic: { message: 'unknown workspace field', line: 4, column: 3 }
    },
    {
        name: 'workspace scalar',
        source: base + 'workspace:\n  packages: all\n',
        diagnostic: { message: 'workspace.packages must be a sequence', line: 4, column: 13 }
    },
    {
        name: 'escaping workspace',
        source: base + 'workspace:\n  packages: [../outside]\n',
        diagnostic: { message: 'workspace package patterns must stay inside the workspace', line: 4, column: 14 }
    },
    {
        name: 'legacy @scope package name',
        source: 'name: "@scope/sample"\nversion: 1.0.0\n',
        diagnostic: { message: 'invalid package name; use lowercase name or ~scope/name', line: 1, column: 7 }
    },
    {
        name: 'prefixes mapping',
        source: base + 'prefixes:\n  "@frontend": zx/frontend\n  "@rx_analysis": rx/analysis\n',
        expected: {
            prefixes: [
                { name: '@frontend', target: 'zx/frontend' },
                { name: '@rx_analysis', target: 'rx/analysis' }
            ]
        }
    },
    {
        name: 'prefixes non-mapping',
        source: base + 'prefixes: []\n',
        diagnostic: { message: 'expected a YAML mapping', line: 3, column: 11 }
    },
    {
        name: 'prefixes key missing @',
        source: base + 'prefixes:\n  frontend: zx/frontend\n',
        diagnostic: { message: 'prefix names must start with @ followed by [a-zA-Z0-9_-]', line: 4, column: 3 }
    },
    {
        name: 'prefixes key containing slash',
        source: base + 'prefixes:\n  "@a/b": zx\n',
        diagnostic: { message: 'prefix names must start with @ followed by [a-zA-Z0-9_-]', line: 4, column: 3 }
    },
    {
        name: 'prefixes target escaping package',
        source: base + 'prefixes:\n  "@a": ../outside\n',
        diagnostic: {
            message: 'prefix targets must be normalized package-relative directory paths',
            line: 4,
            column: 9
        }
    },
    {
        name: 'prefixes absolute target',
        source: base + 'prefixes:\n  "@a": /abs\n',
        diagnostic: {
            message: 'prefix targets must be normalized package-relative directory paths',
            line: 4,
            column: 9
        }
    },
    {
        name: 'prefixes backslash target',
        source: base + 'prefixes:\n  "@a": "a\\\\b"\n',
        diagnostic: {
            message: 'prefix targets must be normalized package-relative directory paths',
            line: 4,
            column: 9
        }
    },
    {
        name: 'prefixes empty target',
        source: base + 'prefixes:\n  "@a": ""\n',
        diagnostic: { message: 'empty strings and NUL are not allowed in this field', line: 4, column: 9 }
    }
]

export default cases
