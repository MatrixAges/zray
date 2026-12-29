構文と動作を簡潔にまとめたページです。完全な関数を見るには[ロジックの記述](/docs/write-logic)から始めてください。

### ファイルの契約

| 種類     | 内容                                                                                         |
| -------- | -------------------------------------------------------------------------------------------- |
| 実行可能 | インポート、型/列挙型のエクスポート（任意の `Context` を含む）、その後に一つのデフォルト関数 |
| 型専用   | 一つ以上の型/列挙型のエクスポート。実行可能なデフォルト関数はない                            |

実行入口は `Input`、`Output` とパラメータ名 `in` を使います。デフォルト実行関数は、任意で `export type Context = { ... }` を宣言し、第 2 引数として読み取り専用オブジェクト（`ctx: Context` または分割束縛 `{ name }: Context`）を受け取れます。`Context` はオブジェクト型に解決される必要があり、`mut` は指定できず、`Seq` / `Cursor` ジェネレータおよび `export extern "c"` 関数では使用できません。また、直接の `<Call>` ではなく RX の `<Provider ... args={{ ... }}>` 経由でのみ供給されます。インポートした実行関数は一つの入力値を受け取ります。関数のインポートには `camelCase`、ローカル値には `snake_case`、型には `PascalCase` を使います。

ZX はセミコロンを使いません。コード内の明示的な `;` は構文エラーです。文は改行で区切り、ブロックの最後の文は `}` で終えられます。オブジェクト型のフィールドはコンマまたは改行で区切ります。文字列とコメント内のセミコロンは通常の内容として扱います。

### Provider コンテキスト引数

```zx
export type Input = string

export type Context = { prefix: string }

export type Output = string

export default function (in: Input, { prefix }: Context): Output {
    return `[${prefix}] ${in}`
}
```

### 値と式

| 構造         | 対応する形式                                                                                                                                       |
| ------------ | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| スカラー     | `void`、`bool`、各整数幅、`f32`、`f64`、`string`                                                                                                   |
| 省略可能な値 | `name?: T` フィールド、独立した型式 `T?`、`null`、`??`                                                                                             |
| コレクション | `T[]` / `Array<T>`、タプル `[T, U]`                                                                                                                |
| 構造化データ | 名前付き型、オブジェクト、列挙型                                                                                                                   |
| コンテキスト | `export type Context = { ... }`、`(in: Input, ctx: Context)` / `({ name }: Context)`（`<Provider args={{ ... }}>` 由来の読み取り専用オブジェクト） |
| 分岐         | `if`、早期 `return`、条件式                                                                                                                        |
| 束縛         | `const`、タプルの分解、`_` による破棄                                                                                                              |
| 可変束縛     | `mut name = place`、`mut bucket = m.get(k) ?? init`、`mut param: T`、`step(mut x)`                                                                 |
| ブール演算   | 短絡評価する `&&` と `\|\|`（混在時は括弧必須）；縦並び `condition` リスト `( - a - and/or b )`                                                    |
| 文字列       | バイト単位の等値比較。対応するスカラーのテンプレート展開                                                                                           |
| コピー       | `copy(value)`                                                                                                                                      |
| 変換         | `map`、`filter`、`reduce` の、キャプチャしない式コールバック                                                                                       |
| 条件付き反復 | `loop(initial, { while, next })` または `loop(initial, { while, do })`                                                                             |

汎用の `for` 文と `while` 文には対応しません。`loop` 内の `while` 規則は使えます。[コレクションと所有権](/docs/collections-and-ownership)を参照してください。

テンプレート本文の実際の CR と CRLF 改行は LF に正規化されます。明示的な `\r` エスケープは CR のままです。LF、U+2028、U+2029 は保持され、通常の文字列の規則は変わりません。

### 前提にできない機能

`let`、`var`、`for`、`while`、`throw`、汎用クロージャ、ユーザー定義ジェネリクスは使えません。見慣れた構文でも、TypeScript との互換性を約束するものではありません。生成プログラムの下で JavaScript ランタイムが動いているわけでもありません。

### ケイパビリティ

`zig:` と `lib:` のインポートには、ホストのコンパイラ統合による明示的な外部登録が必要です。任意のモジュールをダウンロードしたり、CLI からネイティブ関数を自動利用したりする仕組みではありません。State 操作もホストのコンパイル・実行コンテキストに依存します。

### 実行時の意味

数値のビット幅は明示的なままです。無効な算術や添字は実行時に失敗することがあります。リストを変更する操作は入力の束縛を消費し、更新したリストを返します。型検査の成功は、業務上の前提やホストのトランザクション動作の正しさを証明しません。

詳細は[型と値](/docs/types-and-values)、[コレクションと所有権](/docs/collections-and-ownership)、[現在のコンパイラ契約](https://github.com/MatrixAges/zray/blob/master/packages/compiler/README.md)を参照してください。

### ブール式グループ化と condition リスト

`&&` と `||` を明示的な括弧なしで混在させることはできません（`??`、ビット演算、算術演算と同じ規則です）。`a || (b && c)` や `(a && b) || c` のように括弧で囲むか、名前付き `const` 束縛または `condition` リストの項目に分けて記述してください。

インラインの `&&` と `||` 式は 1 行に収めます（通常は最大 3 項、`if (...)` の直接条件は最大 2 項）。複数項の論理式が改行をまたぐ場合（`=`、`:`、`=>`、`return`、`if (` の直後での折り返しを含む）は、縦並びの `condition` リスト `( - a - and/or b )` に書き換えてください（`and`、`or`、`xor`、`nand`、`nor`、および別名 `&&`/`||` が使え、上から下への左結合で評価され、`xor` 以外は短絡評価し、入れ子は不可です）。各項目の式は **60 列以内** の 1 行（かつ最大 3 論理項）に保ち、長い項目は別の名前付き `const` 束縛へ展開します。単一項の比較や関数呼び出しの折り返し、および複数行の配列・呼び出し引数内の 1 行項目は引き続き有効です。

`match { ... }` 式では、複数項の分岐条件が改行をまたぐか **60 列** を超える場合、分岐内で直接インライン `condition` リスト `( - a - and/or b ) => result` を使うことが許可・推奨されます。単一項の分岐条件が改行をまたぐ・60 列を超える場合、またはリスト項目が 60 列を超える場合は、外側の `const` 束縛へ展開してください。

```zx
export type Input = {
    enabled: bool,
    cancelled: bool,
    override: bool,
    amount: u64,
    minimum: u64
}

export type Output = string

export default function (in: Input): Output {
    const can_ship = in.override || (in.enabled && !in.cancelled)

    const eligible = (
        - in.enabled
        - and !in.cancelled
        - or in.override
    )

    if (!can_ship || !eligible) {
        return "blocked"
    }

    return match {
        (
            - in.amount >= in.minimum
            - and !in.cancelled
            - and in.enabled
        ) => "approved",
        _ => "override"
    }
}
```

### match 式

match 式には二つの形式があります。`match { ... }` は完全な真偽条件で結果を選び、`match value { ... }` は対象の値で結果を選びます。`=>` の右側が結果、`_` が既定分岐です。

```zx
const shipping = match {
    discounted >= in.free_shipping_minimum => 0,
    _ => in.shipping_fee
}

const label = match status {
    "paid" => "ready",
    "pending" => "waiting",
    _ => "blocked"
}
```

条件は記述順に確認し、選ばれた結果だけを評価します。値モードの対象は一度だけ評価し、void 以外のスカラーまたは列挙型に限定します。末尾に唯一の `_` 分岐が必要で、末尾カンマを許可します。結果の型は一致する必要があります。`&&` と `||` を括弧なしで混在させず、複数項の分岐条件が改行をまたぐか 60 列を超える場合はインライン `condition` リスト `( - a - and/or b ) => result` を使ってください（改行をまたぐ・60 列を超える単一項分岐、および 60 列を超えるリスト項目は外側の `const` 束縛へ展開します）。連鎖比較およびオブジェクト/タプルの構造分解パターンには対応しません。

### 型付き JSON (std:json)

`"std:json"` から `json` をインポートすると、`<T>` の型引数を書かずに静的型付きの JSON デコードとエンコードを行えます。`json.decode(raw)` と `json.tryDecode(raw)` は `string` または `u8[]` を受け取り、明示的な型注釈（`const value: Type = ...`）、関数の戻り値 `Output`、フィールドや引数の期待型、あるいは `const [err, value]: [_, Type] = try json.decode(raw)` の文脈からターゲット型を静的に推論します。`json.tryDecode(raw)` は省略可能なターゲット型 `T?` を要求し、デコード失敗時に `null` を返します。

`json.encode(value)` はコンパクトな JSON 文字列を出力し、`json.encodePretty({ value, indent })` はインデント付きで整形します（`indent` は省略可能な `u8` または `u64` で、既定値は `2`、上限は `16` です）。対応型は、スカラー（`bool`、各整数幅、`f32`、`f64`、`string`）、省略可能型 `T?` / `name?: T`（キー省略および `null` のどちらも `null` にデコード）、リスト `T[]`、固定タプル `[A, B]`、オブジェクトと構造体（未知のフィールドは読み飛ばし、重複した既知フィールドや必須フィールドの欠落は拒否）、ユニット列挙型（バリアント名の文字列としてエンコード/デコード）、タグ付き共用体（ペイロードなしの文字列または単一キーオブジェクト `{"Variant": payload}`）、`Map<string, V>`、および動的サブツリー用のエスケープハッチ `JsonValue` です。

```zx
import json from "std:json"
import { JsonValue } from "std:json"

export enum Role {
    Admin,
    Member
}

export enum Payload {
    Empty,
    Note(string)
}

export type User = {
    name: string,
    role: Role,
    tags: string[],
    nickname?: string,
    pair: [u64, string],
    scores: Map<string, u64>,
    payload: Payload,
    extra: JsonValue
}

export type Input = { raw: string, strict: bool }

export type Output = { compact: string, pretty: string, valid: bool }

export default function (in: Input): Output {
    if (in.strict) {
        const user: User = json.decode(in.raw)

        return {
            compact: json.encode(user),
            pretty: json.encodePretty({ value: user, indent: 2 }),
            valid: true
        }
    }

    const maybe: User? = json.tryDecode(in.raw)

    if (maybe.is_null) {
        return { compact: "", pretty: "", valid: false }
    }

    return {
        compact: json.encode(maybe),
        pretty: json.encodePretty({ value: maybe }),
        valid: true
    }
}
```
