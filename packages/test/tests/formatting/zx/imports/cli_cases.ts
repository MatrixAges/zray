const body = `export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    return in
}
`

const cases = [
    {
        name: 'fixed value and type categories',
        source: `import type { LocalType } from "./zeta"
import type { RootType } from "@/zeta"
import type { PackageType } from "zeta"
import type { CType } from "c:zeta"
import type { ZigType } from "zig:zeta"
import type { StdType } from "std:zeta"
import localFn from "./zeta"
import { Mode } from "@/mode"
import packageFn from "zeta"
import cFn from "c:zeta"
import zigFn from "zig:zeta"
import stdFn from "std:zeta"

`,
        expected: `import stdFn from "std:zeta"
import zigFn from "zig:zeta"
import cFn from "c:zeta"
import packageFn from "zeta"

import { Mode } from "@/mode"

import localFn from "./zeta"

import type { StdType } from "std:zeta"
import type { ZigType } from "zig:zeta"
import type { CType } from "c:zeta"
import type { PackageType } from "zeta"
import type { RootType } from "@/zeta"
import type { LocalType } from "./zeta"

`
    },
    {
        name: 'stable same path declarations and named bindings',
        source: 'import second from "./same"\nimport first from "./same"\nimport { Zebra, Alpha } from "./same"\nimport type { OtherType } from "./same"\nimport type { InputType } from "./same"\n\n',
        expected:
            'import second from "./same"\nimport first from "./same"\nimport { Zebra, Alpha } from "./same"\n\nimport type { OtherType } from "./same"\nimport type { InputType } from "./same"\n\n'
    },
    {
        name: 'case sensitive UTF8 and external scoped package',
        source: 'import greek from "./α"\nimport accented from "./É"\nimport lower from "./z"\nimport upper from "./Z"\nimport parent from "../parent"\nimport root from "@/root"\nimport ordinary from "alpha"\nimport scoped from "~scope/zeta"\n\n',
        expected:
            'import ordinary from "alpha"\nimport scoped from "~scope/zeta"\n\nimport root from "@/root"\n\nimport parent from "../parent"\nimport upper from "./Z"\nimport lower from "./z"\nimport accented from "./É"\nimport greek from "./α"\n\n'
    },
    {
        name: 'line comments stay attached',
        source: 'import zeta from "./zeta" // zeta 尾注释\nimport alpha from "./alpha" // alpha tail\n\n',
        expected: 'import alpha from "./alpha" // alpha tail\nimport zeta from "./zeta" // zeta 尾注释\n\n'
    },
    {
        name: 'internal and trailing block comments stay attached',
        source: 'import { /* inside */ Zebra, Alpha } from "./zeta" /* zeta */\nimport first from "./alpha" /* alpha */\n\n',
        expected:
            'import first from "./alpha" /* alpha */\nimport { /* inside */ Zebra, Alpha } from "./zeta" /* zeta */\n\n'
    },
    {
        name: 'file header pins first import',
        source: '// file header\nimport zeta from "./zeta"\nimport beta from "./beta"\nimport alpha from "./alpha"\n\n',
        expected:
            '// file header\nimport zeta from "./zeta"\nimport alpha from "./alpha"\nimport beta from "./beta"\n\n'
    },
    {
        name: 'independent comment separates sorting sections',
        source: 'import delta from "./delta"\nimport alpha from "./alpha"\n// boundary\nimport zeta from "./zeta"\nimport gamma from "./gamma"\nimport beta from "./beta"\n\n',
        expected:
            'import alpha from "./alpha"\nimport delta from "./delta"\n// boundary\nimport zeta from "./zeta"\nimport beta from "./beta"\nimport gamma from "./gamma"\n\n'
    },
    {
        name: 'multiline trailing comment moves as one unit',
        source: 'import zeta from "./zeta" /* first line\nsecond line */\nimport alpha from "./alpha"\n\n',
        expected: 'import alpha from "./alpha"\nimport zeta from "./zeta" /* first line\nsecond line */\n\n'
    },
    { name: 'no imports', source: '', expected: '' },
    {
        name: 'single import',
        source: 'import single from "./single"\n\n',
        expected: 'import single from "./single"\n\n'
    },
    {
        name: 'excess internal blank lines',
        source: 'import alpha from "./alpha"\n\n\nimport zeta from "./zeta"\n\n',
        expected: 'import alpha from "./alpha"\nimport zeta from "./zeta"\n\n'
    },
    {
        name: 'local prefix hoists sorted above value imports and keeps compat default import',
        file: 'anc/d1/d2/imports.zx',
        manifest: 'name: cli_cases\nversion: 0.1.0\n',
        source: 'import localFn from "./zeta"\nimport prefix zebra from "^anc/zeta"\nimport prefix from "./prefix"\nimport prefix alpha from "./alpha"\nimport alphaFn from "@alpha/one"\nimport zebraFn from "@zebra/two"\n\n',
        expected:
            'import prefix alpha from "./alpha"\nimport prefix zebra from "^anc/zeta"\n\nimport alphaFn from "@alpha/one"\nimport zebraFn from "@zebra/two"\n\nimport prefix from "./prefix"\nimport localFn from "./zeta"\n\n'
    },
    {
        name: 'new prefix, ancestor, scoped package, and descending ..N/ groups',
        file: 'anc/zeta/x1/x2/d1/d2/d3/d4/d5/d6/d7/d8/d9/d10/d11/d12/imports.zx',
        manifest: 'name: cli_cases\nversion: 0.1.0\nprefixes:\n  "@pkg_a": a\n',
        source: 'import type { LocalType } from "./two/local"\nimport type { Parent1Type } from "../two/parent1"\nimport type { Parent2Type } from "../../two/parent2"\nimport type { Up3Type } from "..3/two/up3"\nimport type { Up4Type } from "..4/two/up4"\nimport type { CaretAncType } from "^anc/two/types"\nimport type { PrefixPkgType } from "@pkg_a/two/types"\nimport type { PrefixAlphaType } from "@alpha/two/types"\nimport type { RootType } from "@/two/types"\nimport type { ScopedType } from "~scope/pkg"\nimport type { StdType } from "std:zeta"\nimport localFn from "./one/local"\nimport parent1Fn from "../one/parent1"\nimport parent2Fn from "../../one/parent2"\nimport up3Fn from "..3/one/up3"\nimport up4Fn from "..4/one/up4"\nimport up12Fn from "..12/one/up12"\nimport caretZetaFn from "^zeta/one/fn"\nimport caretAncFn from "^anc/one/fn"\nimport prefixPkgFn from "@pkg_a/one/fn"\nimport prefixBetaFn from "@beta/one/fn"\nimport prefixAlphaFn from "@alpha/one/fn"\nimport rootFn from "@/one/fn"\nimport scopedFn from "~scope/pkg"\nimport pkgFn from "alpha/fn"\nimport cFn from "c:zeta"\nimport zigFn from "zig:zeta"\nimport stdFn from "std:zeta"\nimport prefix beta from "./sub_b"\nimport prefix alpha from "./sub_a"\n\n',
        expected:
            'import prefix alpha from "./sub_a"\nimport prefix beta from "./sub_b"\n\nimport stdFn from "std:zeta"\nimport zigFn from "zig:zeta"\nimport cFn from "c:zeta"\nimport pkgFn from "alpha/fn"\nimport scopedFn from "~scope/pkg"\n\nimport rootFn from "@/one/fn"\nimport prefixAlphaFn from "@alpha/one/fn"\nimport prefixBetaFn from "@beta/one/fn"\nimport prefixPkgFn from "@pkg_a/one/fn"\nimport caretAncFn from "^anc/one/fn"\nimport caretZetaFn from "^zeta/one/fn"\n\nimport up12Fn from "..12/one/up12"\nimport up4Fn from "..4/one/up4"\nimport up3Fn from "..3/one/up3"\nimport parent2Fn from "../../one/parent2"\nimport parent1Fn from "../one/parent1"\nimport localFn from "./one/local"\n\nimport type { StdType } from "std:zeta"\nimport type { ScopedType } from "~scope/pkg"\nimport type { RootType } from "@/two/types"\nimport type { PrefixAlphaType } from "@alpha/two/types"\nimport type { PrefixPkgType } from "@pkg_a/two/types"\nimport type { CaretAncType } from "^anc/two/types"\nimport type { Up4Type } from "..4/two/up4"\nimport type { Up3Type } from "..3/two/up3"\nimport type { Parent2Type } from "../../two/parent2"\nimport type { Parent1Type } from "../two/parent1"\nimport type { LocalType } from "./two/local"\n\n'
    },
    {
        name: 'single ..1/ import normalizes to ../',
        file: 'd1/d2/d3/imports.zx',
        manifest: 'name: cli_cases\nversion: 0.1.0\n',
        source: 'import foo from "..1/foo"\n\n',
        expected: 'import foo from "../foo"\n\n'
    },
    {
        name: 'single ..2/ import normalizes to ../../',
        file: 'd1/d2/d3/imports.zx',
        manifest: 'name: cli_cases\nversion: 0.1.0\n',
        source: 'import bar from "..2/bar"\n\n',
        expected: 'import bar from "../../bar"\n\n'
    },
    {
        name: 'multi-import ..1/ and ..2/ normalize and sort with ../ and ../../',
        file: 'd1/d2/d3/d4/imports.zx',
        manifest: 'name: cli_cases\nversion: 0.1.0\n',
        source: 'import foo from "..1/one/foo"\nimport bar from "..2/one/bar"\nimport alpha2 from "../../two/alpha"\nimport alpha1 from "../two/alpha"\nimport baz from "..3/baz"\nimport local from "./local"\n\n',
        expected:
            'import baz from "..3/baz"\nimport bar from "../../one/bar"\nimport alpha2 from "../../two/alpha"\nimport foo from "../one/foo"\nimport alpha1 from "../two/alpha"\nimport local from "./local"\n\n'
    },
    {
        name: 'single ../../../ import folds to ..3/',
        file: 'd1/d2/d3/d4/imports.zx',
        manifest: 'name: cli_cases\nversion: 0.1.0\n',
        source: 'import helper from "../../../a/b"\n\n',
        expected: 'import helper from "..3/a/b"\n\n'
    },
    {
        name: 'single ../../../../ import folds to ..4/',
        file: 'd1/d2/d3/d4/d5/imports.zx',
        manifest: 'name: cli_cases\nversion: 0.1.0\n',
        source: 'import base from "../../../../c"\n\n',
        expected: 'import base from "..4/c"\n\n'
    },
    {
        name: 'multi-import ../../../ and ../../../../ fold and sort ..4/ > ..3/ > ../../ > ../ > ./',
        file: 'd1/d2/d3/d4/d5/imports.zx',
        manifest: 'name: cli_cases\nversion: 0.1.0\n',
        source: 'import local from "./local"\nimport one from "../one"\nimport two from "../../two"\nimport up3 from "../../../a/b"\nimport up4 from "../../../../c"\n\n',
        expected:
            'import up4 from "..4/c"\nimport up3 from "..3/a/b"\nimport two from "../../two"\nimport one from "../one"\nimport local from "./local"\n\n'
    }
].map(entry => ({ ...entry, source: entry.source + body, expected: entry.expected + body }))

export default cases

function expression(name: string, source: string, expected = source) {
    const module = (value: string) => body.replace('return in', `return ${value}`)

    return { name, source: module(source), expected: module(expected) }
}

function widthCase(columns: number) {
    const text = 'x'.repeat(columns - '    return ["", "b"]'.length)
    const source = `[
        "${text}",
        "b"
    ]`

    return expression(`${columns} columns`, source, columns <= 90 ? `["${text}", "b"]` : source)
}

function objectType(name: string, fields: string, expected = fields) {
    const declaration = (value: string) => body.replace('Input = u64', `Input = ${value}`)

    return { name, source: declaration(fields), expected: declaration(expected) }
}

function signature(name: string, source: string, expected = source) {
    const module = (header: string) => `${body}
${header}
    const unequal = negated ? op == BinaryOperator.Equal : op == BinaryOperator.NotEqual

    return unequal ? fact : null
}
`

    return { name, source: module(source), expected: module(expected) }
}

function defaultSignature(
    name: string,
    context_type: string,
    header: string,
    expected_header = header,
    ret = 'ctx.name'
) {
    const build = (sig: string) => `export type Input = u64

export type Context = ${context_type}

export type Output = string

${sig}
    return ${ret}
}
`

    return { name, source: build(header), expected: build(expected_header) }
}

const comparison = `function comparison(
    expressions: Expressions,
    aliases: Alias[],
    condition: Comparison
): Fact? {`

const lowerBound = `function lowerBound(
    expressions: Expressions,
    aliases: Alias[],
    pair: LowerBound
): Fact? {`

const recordType = `{
    x: u32,
    y: u32,
    width: u32,
    height: u32
}`

const frameArray = `match {
        ready => [],
        _ => [{
            ...frame,
            token: kind == ExpressionsKind.EnumType ? Token.EnumOpen : Token.ErrorSetOpen
        }]
    }`

const stateCall = `stateName({
        names: current.source.names,
        index,
        key: stateKey({ keys: current.source.keys, index })
    })`

export const containers = [
    signature('95 column header keeps parameters multiline', comparison),
    signature(
        'restore a return type split after the colon',
        'function comparison(expressions: Expressions, aliases: Alias[], condition: Comparison):\n    Fact? {',
        comparison
    ),
    signature(
        '90 column header includes the return type and opening brace',
        lowerBound,
        'function lowerBound(expressions: Expressions, aliases: Alias[], pair: LowerBound): Fact? {'
    ),
    signature('inline object result counts through the block', lowerBound.replace('Fact?', '{ x: u32 }')),
    signature('generic result counts past its comma', lowerBound.replace('Fact?', 'Map<K, Value>')),
    signature(
        'multiline result only counts its opening brace',
        lowerBound.replace('Fact?', recordType),
        `function lowerBound(expressions: Expressions, aliases: Alias[], pair: LowerBound): ${recordType} {`
    ),
    defaultSignature(
        'Context identifier header stays inline',
        '{ name: string }',
        'export default function (in: Input, ctx: Context): Output {'
    ),
    defaultSignature(
        'multiline Context identifier header collapses to one line',
        '{ name: string }',
        'export default function (\n    in: Input,\n    ctx: Context\n): Output {',
        'export default function (in: Input, ctx: Context): Output {'
    ),
    defaultSignature(
        'Context destructuring header stays inline',
        '{ name: string }',
        'export default function (in: Input, { name }: Context): Output {',
        'export default function (in: Input, { name }: Context): Output {',
        'name'
    ),
    defaultSignature(
        'multiline Context destructuring header collapses to one line',
        '{ name: string }',
        'export default function (\n    in: Input,\n    {\n        name\n    }: Context\n): Output {',
        'export default function (in: Input, { name }: Context): Output {',
        'name'
    ),
    defaultSignature(
        'long >90-column Context nested destructuring wraps parameters',
        '{\n    alpha_name: string,\n    beta_name: string,\n    nested: { gamma_name: string, delta_name: string },\n    extra: u64\n}',
        'export default function (in: Input, { alpha_name, beta_name, nested: { gamma_name, delta_name } }: Context): Output {',
        'export default function (\n    in: Input,\n    { alpha_name, beta_name, nested: { gamma_name, delta_name } }: Context\n): Output {',
        'alpha_name'
    ),
    defaultSignature(
        'over-90-column Context nested destructuring wraps pattern object too',
        '{\n    alpha_long_name: string,\n    beta_long_name: string,\n    nested: { gamma_long_name: string, delta_long_name: string },\n    extra: u64\n}',
        'export default function (in: Input, { alpha_long_name, beta_long_name, nested: { gamma_long_name, delta_long_name } }: Context): Output {',
        'export default function (\n    in: Input,\n    {\n        alpha_long_name,\n        beta_long_name,\n        nested: { gamma_long_name, delta_long_name }\n    }: Context\n): Output {',
        'alpha_long_name'
    ),
    expression('wide object stays attached to array', frameArray),
    expression(
        'reattach a wide object to its array',
        `match {
        ready => [],
        _ => [
            {
                ...frame,
                token: kind == ExpressionsKind.EnumType ? Token.EnumOpen : Token.ErrorSetOpen
            }
        ]
    }`,
        frameArray
    ),
    expression(
        'short object array collapses before attachment',
        '[\n        {\n            a: 1,\n            b: 2\n        }\n    ]',
        '[{ a: 1, b: 2 }]'
    ),
    expression(
        'nested call and array attach to a wide object',
        `foo(
        [
            {
                ...frame,
                token: kind == ExpressionsKind.EnumType ? Token.EnumOpen : Token.ErrorSetOpen
            }
        ]
    )`,
        `foo([{
        ...frame,
        token: kind == ExpressionsKind.EnumType ? Token.EnumOpen : Token.ErrorSetOpen
    }])`
    ),
    expression('partial array', '[a,\n        b]', '[a, b]'),
    expression('three items and trailing comma', '[\n        a,\n        b,\n        c,\n    ]', '[a, b, c]'),
    expression('object', '{\n        a: 1,\n        b: 2\n    }', '{ a: 1, b: 2 }'),
    expression('empty object', '{\n    }', '{}'),
    expression(
        'unary minus in a spread object',
        '{\n        ...value,\n        floating: -value.floating\n    }',
        '{ ...value, floating: -value.floating }'
    ),
    expression('signed arguments', 'foo(\n        -1,\n        -x\n    )', 'foo(-1, -x)'),
    expression('ternary branches', 'foo(\n        ok ? left : right\n    )', 'foo(ok ? left : right)'),
    expression('member continuation', 'foo(\n        value\n            .name\n    )', 'foo(value.name)'),
    expression('call', 'foo(\n        a,\n        b\n    )', 'foo(a, b)'),
    expression(
        'nested call and array',
        `strings.join(
        "",
        [
            view_prefix,
            state
        ]
    )`,
        'strings.join("", [view_prefix, state])'
    ),
    expression('nested trailing commas', 'foo(\n        { a: 1, },\n    )', 'foo({ a: 1 })'),
    widthCase(90),
    widthCase(91),
    expression('four items', '[\n        a,\n        b,\n        c,\n        d\n    ]'),
    expression('numeric table', '[\n        1, 2, 3, 4\n    ]'),
    expression('comment', '[\n        a, // keep\n        b\n    ]'),
    expression('nested comment', 'foo([\n        a, // keep\n        b\n    ])'),
    expression('single multiline argument', 'foo({\n        a: 1,\n        b: 2,\n        c: 3,\n        d: 4\n    })'),
    expression('operator continuation', 'foo(\n        a +\n            b,\n        c\n    )', 'foo(a + b, c)'),
    expression(
        'wide single object keeps call attached',
        `stateName({
        names: current.source.names,
        index,
        key: stateKey({
            keys: current.source.keys,
            index
        })
    })`,
        stateCall
    ),
    expression(
        'reattach an already split wide object',
        `stateName(
        {
            names: current.source.names,
            index,
            key: stateKey({ keys: current.source.keys, index })
        }
    )`,
        stateCall
    ),
    objectType('object type', '{\n    a: u64,\n    b: u64\n}', '{ a: u64, b: u64 }'),
    objectType(
        'map comma belongs to the type arguments',
        '{\n    nodes: BuilderNode[],\n    inputs: Port[],\n    table: Map<string, u32>\n}',
        '{ nodes: BuilderNode[], inputs: Port[], table: Map<string, u32> }'
    ),
    objectType(
        'set and vector fields',
        '{\n    keys: Set<string>,\n    ids: Vec<u64, 4>,\n    mask: Vec<bool, 16>,\n}',
        '{ keys: Set<string>, ids: Vec<u64, 4>, mask: Vec<bool, 16> }'
    ),
    objectType(
        'nested generic array',
        '{\n    items: Map<string, Set<string>>[],\n    count: u32\n}',
        '{ items: Map<string, Set<string>>[], count: u32 }'
    ),
    objectType(
        'arrays of optional values',
        '{\n    values: u32?[],\n    lengths: u64?[][]\n}',
        '{ values: u32?[], lengths: u64?[][] }'
    ),
    objectType(
        'optional values before commas',
        '{\n    explicit_pt: u32?,\n    target_pt: u32?,\n    has_param: bool\n}',
        '{ explicit_pt: u32?, target_pt: u32?, has_param: bool }'
    ),
    objectType('optional field after a nested type', '{\n    data: { id: u64 }\n    name?: string\n}'),
    objectType('newline-separated fields', '{\n    key: string\n    value: string\n}'),
    objectType(
        'newline-separated array fields',
        '{\n    ids: u32[]\n    kinds: u8[]\n    owners: string[]\n    members: string[]\n}'
    ),
    objectType(
        'comma-separated fields',
        '{\n    kind: u8,\n    owner: string,\n    member: string\n}',
        '{ kind: u8, owner: string, member: string }'
    ),
    {
        name: 'generic Box type declaration stays inline and collapses multiline object',
        source: `export type Box<T> = {
    value: T
}

export type Input = Box<u64>

export type Output = u64

export default function (in: Input): Output {
    return in.value
}
`,
        expected: `export type Box<T> = { value: T }

export type Input = Box<u64>

export type Output = u64

export default function (in: Input): Output {
    return in.value
}
`
    },
    {
        name: 'generic Pair type declaration collapses multiline object',
        source: `export type Pair<K, V> = {
    first: K,
    second: V
}

export type Input = Pair<u64, u64>

export type Output = u64

export default function (in: Input): Output {
    return in.first + in.second
}
`,
        expected: `export type Pair<K, V> = { first: K, second: V }

export type Input = Pair<u64, u64>

export type Output = u64

export default function (in: Input): Output {
    return in.first + in.second
}
`
    },
    {
        name: 'generic named 0-arg default function header stays inline',
        source: `export type LinkedList<T> = { values: T?[] }

export default function empty<T>(): LinkedList<T> {
    return { values: [] }
}
`,
        expected: `export type LinkedList<T> = { values: T?[] }

export default function empty<T>(): LinkedList<T> {
    return { values: [] }
}
`
    },
    {
        name: 'generic named mut default and private function headers stay inline',
        source: `export type LinkedList<T> = { values: T?[] }

export default function pushBack<T>(mut list: LinkedList<T>, item: T): u32 {
    return allocSlot(mut list, item)
}

function allocSlot<T>(mut list: LinkedList<T>, item: T): u32 {
    const [next, id] = list.values.append(item)

    list.values = next

    return id
}
`,
        expected: `export type LinkedList<T> = { values: T?[] }

export default function pushBack<T>(mut list: LinkedList<T>, item: T): u32 {
    return allocSlot(mut list, item)
}

function allocSlot<T>(mut list: LinkedList<T>, item: T): u32 {
    const [next, id] = list.values.append(item)

    list.values = next

    return id
}
`
    }
]
