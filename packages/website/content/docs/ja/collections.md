ZX では、リスト変換と所有権が明示されます。入力コレクションは借用データとして扱い、消費する操作に所有値が必要なら `copy(x)` でコピーします。

### 汎用ループなしで変換する

```zx
export type Input = u64[][]

export type Output = u64[]

export default function (in: Input): Output {
    return in.map(
        (row) =>
            row.filter((item) => item > 2).value.reduce(
                (sum, item) => sum + item,
                0
            ).part
    ).value
}
```

`map` と `filter` のコールバックは一引数です。`reduce` は二引数のコールバックと、明示的な累積値の初期値を受け取ります。本体は式でなければならず、外側の値や State ハンドルをキャプチャできません。インポートした関数は呼び出せます。

### 状態に応じて繰り返す

`loop` は初期状態とインラインの規則を受け取り、同じ型の最終状態を返します。`while` が先に条件を確認し、真の場合に `next` が状態を更新します。

```zx
const result = loop(initial, {
    while: state => state.remaining > 0,
    next: state => {
        state.remaining -= 1
        state.processed += 1
    }
})
```

`next` の代わりに `do` を使うと、最初に一度更新し、その後で更新済みの状態を判定します。両方を同時には指定できません。条件は `bool` を返し、ステップは更新ブロックで記述します。ブロックではローカルの `const`、`if`、`switch` を使えますが、`return` や State への書き込みはできません。

コールバックは外側の変数をキャプチャできません。必要なデータは初期状態に含めてください。既存の初期状態の束縛は変更されず、呼び出し後も読み取れます。結果は外側の新しい `const` に束縛します。RX では `Call.fn` で loop を含む ZX モジュールを呼び出します。属性値の中で関数やメソッドは呼び出せません。`forEach` は提供しません。

コンパイラは通常の Zig ループを生成します。記憶領域の再利用は所有権と別名の解析に依存し、すべての操作が割り当てなしになるわけではありません。詳しい構文と検証範囲は [loop リファレンス（中国語）](https://github.com/MatrixAges/zray/blob/master/docs/2026-10-06/loop使用参考.md)を参照してください。

### 更新後のリストを引き継ぐ

消費する操作はタプルを返します。結果のリストを新しい名前に束縛し、不要な結果は `_` で捨てます。

```zx
export type Input = u64[]

export type Output = u64[]

export default function (in: Input): Output {
    const items = copy(in)

    const [with_item, _] = items.push(7)
    const [rest, removed] = with_item.pop()
    const [ordered, _] = rest.sort()
    const [reversed, _] = ordered.reverse()

    return reversed
}
```

消費した後は、古いリストの束縛を再利用できません。別の分岐で元の値を残したい場合は、所有権が分かれる地点で `copy(x)` を使ってコピーしてください。

### 操作の結果

| 操作                                 | 結果          | 制約                                                      |
| ------------------------------------ | ------------- | --------------------------------------------------------- |
| `push(item)`                         | `[T[], void]` | 元のリストを消費する                                      |
| `concat(items)`                      | `[T[], void]` | 更新後のリストを生成する                                  |
| `pop()`                              | `[T[], T?]`   | 取り除いた値は省略可能                                    |
| `sort()`                             | `[T[], void]` | 数値または文字列の要素のみ。比較関数は指定できない        |
| `reverse()`                          | `[T[], void]` | 並べ替えたリストを返す                                    |
| `splice(start, count, replacements)` | `[T[], T[]]`  | `start` と `count` は `u64`。二つ目の結果は取り除いた要素 |

リストの添字アクセスには境界検査があり、失敗することがあります。範囲外アクセスを、省略可能な値を返す検索として使わないでください。

### 可変値セマンティクス（`mut`）

所有権を持つコンテナや固定長配列を複数ステップで更新する場合、ZX では値セマンティクスと決定的なメモリ解放を保ったまま、関数ローカルな `mut` 射影と `mut` 引数を使用できます。

- **単一所有者の 24 バイトコンテナ配置と決定的解放**：リスト（`T[]`）、`Map<K, V>`、`Set<T>` は単一所有者の 24 バイトコンテナ表現を持ち、ガベージコレクタや参照カウントなしで所有権の終了時に決定的に解放されます。`mut` によるその場更新は所有ストレージを直接書き換えるため、変更後も古いスナップショットを保持したい場合にだけ明示的に `copy(x)` を呼び出してください。
- **ローカル `mut` スロット・要素射影**：所有権のある左辺値式に対してローカル `mut` 射影を束縛できます（`mut xs = buf`、`mut node = s.nodes[i]`）。また、`mut bucket = s.m.get(k) ?? []` のように 1 回の探索で `Map` のスロットをその場で更新できます。束縛後は要素やフィールドを直接書き換えられます（`xs[0] = 1`、`node.count += 1`、`bucket = bucket.push(v).value`）。右辺には場所式または `m.get(k) ?? init` を指定し、リテラルやコンストラクタ呼び出しを直接置いてはいけません。
- **`mut` 引数と内部転送**：非公開および公開の ZX 関数は `mut` 引数を宣言できます（`function step(mut items: u64[], delta: u64): void`）。外側の呼び出し元では実引数の前に `mut` を明記します（`step(mut items, delta)`）。一方、`mut` 関数または `mut` 射影の内部から別の `mut` ヘルパーへそのまま転送する場合は、呼び出し側の `mut` を省略します（`bumpAt(items, delta)`）。

```zx
export type Entry = { key: u64, value: u64 }

export type Input = { entries: Entry[], bonus: u64 }

export type Output = { grouped: Map<u64, u64[]>, total: u64 }

export default function (in: Input): Output {
    const buf: u64[] = Array.filled(in.entries.length, 0)
    const grouped: Map<u64, u64[]> = Map.empty()

    mut xs = buf

    if (xs.is_not_empty) {
        xs[0] = 1
    }

    return loop({ i: 0, totals: xs, grouped }, {
        while: s => s.i < in.entries.length,
        next: s => {
            const entry = in.entries[s.i]
            mut bucket = s.grouped.get(entry.key) ?? []
            bucket = bucket.push(entry.value).value
            stepTotals(mut s.totals, s.i, in.bonus)
            s.i += 1
        },
        return: s => ({
            grouped: s.grouped,
            total: s.totals.reduce((acc, v) => acc + v, 0).part
        })
    })
}

function stepTotals(mut totals: u64[], index: u64, bonus: u64): void {
    bumpAt(totals, index, bonus)
}

function bumpAt(mut totals: u64[], index: u64, bonus: u64): void {
    totals[index] += bonus
}
```

`mut` 借用には厳格な関数ローカル排他性とゼロエスケープ境界が適用されます。

- **読み取り専用ルートは `mut` 借用不可**：関数入力（`in`、`in.*`）、`useState` スナップショット、モジュールの `export const`、`walk` フレーム、`loop` が捕捉した外側の読み取り専用束縛は、`mut` として射影・引数渡し・書き込みできません。
- **呼び出し側の `mut` 規約**：外側の呼び出しでは `mut` 引数にのみ `mut` を付け、非 `mut` 引数には付けません。`mut` 関数または `mut` 射影の内部から転送するときは `mut` を省略します。
- **重複読み取りと二重 `mut` 借用の禁止**：1 つの呼び出しや生存区間内で、同じルートまたは重なる添字に対する読み取りと `mut` 借用を重ねてはいけません。読み取り専用の部分式は先に束縛し（`step(mut xs, xs.length)` ではなく先に `const n = xs.length` として `step(mut xs, n)` を呼ぶ）、`swap(mut a[i], mut a[j])` のような二重借用や、`mut` 射影が生存中の親コンテナの読み取りを避けてください。
- **ゼロエスケープ**：`mut` 束縛や射影を `return` で返したり、クロージャ（`.map`、`.parallelMap`、`async` タスク）やジェネレータの `yield` で捕捉したり、`extern "c"` の引数に使ったりすることはできません。
- **純粋なモジュール境界**：RX の `<Call>`、`<Module>`、`<Loop>` 境界は値入力・値出力のみを扱い、`mut` 引数を持つ ZX 関数は呼び出せません。

割り当ての寿命はホストが管理します。リストを返しても、その arena がガベージコレクタへ渡されるわけではありません。[ホストとの統合](/docs/host-integration)へ進んでください。
