ZX는 리스트 변환과 소유권을 드러냅니다. 입력 컬렉션은 빌린 데이터로 취급하세요. 값을 소비하는 연산에 소유한 값이 필요하면 `copy(x)`로 복사하세요.

### 일반 반복문 없이 변환하기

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

`map`과 `filter`는 인수 하나의 콜백을 받습니다. `reduce`는 인수 두 개의 콜백과 명시적인 누산 초깃값을 받습니다. 콜백 본문은 표현식이며 외부 값이나 State 핸들을 캡처할 수 없습니다. 가져온 함수는 호출할 수 있습니다.

### 상태에 따라 반복하기

`loop`는 초기 상태와 인라인 규칙을 받아 같은 타입의 최종 상태를 반환합니다. `while`이 먼저 상태를 검사하고 조건이 참이면 `next`가 상태를 갱신합니다.

```zx
const result = loop(initial, {
    while: state => state.remaining > 0,
    next: state => {
        state.remaining -= 1
        state.processed += 1
    }
})
```

`next` 대신 `do`를 사용하면 먼저 한 번 갱신한 뒤 갱신된 상태를 검사합니다. 두 규칙을 동시에 지정할 수는 없습니다. 조건은 `bool`을 반환하고 단계는 갱신 블록으로 작성해야 합니다. 블록 안에서 지역 `const`, `if`, `switch`를 사용할 수 있지만 `return`이나 State 쓰기는 허용되지 않습니다.

콜백은 외부 변수를 캡처할 수 없습니다. 필요한 데이터는 초기 상태에 포함하세요. 기존 초기 상태 바인딩은 변경되지 않으며 호출 뒤에도 읽을 수 있습니다. 결과는 외부의 새로운 `const`에 바인딩하세요. RX에서는 `Call.fn`으로 loop가 포함된 ZX 모듈을 호출합니다. 속성 값 안에서 함수나 메서드를 호출할 수 없습니다. `forEach`는 제공하지 않습니다.

컴파일러는 일반 Zig 반복문을 생성합니다. 저장 공간 재사용은 소유권과 별칭 분석에 따라 결정되며, 모든 연산이 할당 없이 실행된다는 뜻은 아닙니다. 구문과 검증 범위는 [loop 참조（중국어）](https://github.com/MatrixAges/zray/blob/master/docs/2026-10-06/loop使用参考.md)를 확인하세요.

### 갱신된 리스트를 이어서 사용하기

값을 소비하는 연산은 튜플을 반환합니다. 결과 리스트를 새 이름에 바인딩하고 불필요한 결과는 `_`로 버리세요.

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

소비 연산 뒤에는 이전 리스트 바인딩을 다시 사용하지 마세요. 다른 분기를 위해 원본을 보존해야 한다면 소유권이 갈라지는 지점에서 `copy(x)`로 복사하세요.

### 연산 결과

| 연산                                 | 결과          | 제약                                                  |
| ------------------------------------ | ------------- | ----------------------------------------------------- |
| `push(item)`                         | `[T[], void]` | 원본 리스트를 소비                                    |
| `concat(items)`                      | `[T[], void]` | 갱신된 리스트 생성                                    |
| `pop()`                              | `[T[], T?]`   | 제거된 값은 선택적 값                                 |
| `sort()`                             | `[T[], void]` | 숫자 또는 문자열 원소, 비교 콜백 없음                 |
| `reverse()`                          | `[T[], void]` | 순서가 뒤집힌 리스트 반환                             |
| `splice(start, count, replacements)` | `[T[], T[]]`  | `start`와 `count`는 `u64`, 두 번째 결과는 제거된 원소 |

리스트 인덱싱은 범위를 검사하며 실패할 수 있습니다. 범위 밖 접근을 선택적 값 조회로 사용하지 마세요.

### 가변 값 의미론(`mut`)

소유한 컨테이너나 고정 길이 배열을 여러 단계에 걸쳐 갱신할 때, ZX는 값 의미론과 결정적 메모리 해제를 유지하면서 함수 내부의 지역 `mut` 프로젝션과 `mut` 매개변수를 제공합니다.

- **단일 소유자 24바이트 컨테이너 레이아웃과 결정적 해제**: 리스트(`T[]`), `Map<K, V>`, `Set<T>`는 가비지 컬렉터나 참조 카운팅 없이 소유권이 끝나는 지점에서 결정적으로 해제되는 단일 소유자 24바이트 컨테이너 표현을 사용합니다. 제자리 `mut` 갱신은 소유한 저장 공간을 직접 수정하므로, 변경 뒤에도 이전 스냅샷을 유지해야 할 때만 명시적으로 `copy(x)`를 호출하세요.
- **지역 `mut` 슬롯 및 원소 프로젝션**: 소유한 위치 표현식에 지역 `mut` 프로젝션을 바인딩하거나(`mut xs = buf`, `mut node = s.nodes[i]`), `mut bucket = s.m.get(k) ?? []`로 단일 탐색 제자리 `Map` 갱신을 수행할 수 있습니다. 바인딩한 뒤에는 원소와 필드를 직접 수정할 수 있습니다(`xs[0] = 1`, `node.count += 1`, `bucket = bucket.push(v).value`). 오른쪽에는 위치 표현식이나 `m.get(k) ?? init`만 올 수 있으며, 리터럴이나 생성자 호출을 직접 둘 수 없습니다.
- **`mut` 매개변수와 내부 전달**: 비공개 및 공개 ZX 함수는 `mut` 매개변수를 선언할 수 있습니다(`function step(mut items: u64[], delta: u64): void`). 바깥 호출 지점에서는 전달하는 인수 앞에 `mut`를 붙여야 합니다(`step(mut items, delta)`). 반면 `mut` 함수나 `mut` 프로젝션 내부에서 기존 `mut` 매개변수나 프로젝션을 다른 `mut` 도우미로 전달할 때는 안쪽 호출에서 `mut`를 생략합니다(`bumpAt(items, delta)`).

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

`mut` 대여는 엄격한 함수 지역 배타성과 비탈출 규칙을 따릅니다.

- **읽기 전용 루트는 `mut`로 대여 불가**: 함수 입력(`in`, `in.*`), `useState` 스냅샷, 모듈 `export const`, `walk` 프레임, `loop`가 캡처한 바깥 읽기 전용 바인딩은 `mut`로 프로젝션하거나 전달하거나 쓸 수 없습니다.
- **호출 지점 `mut` 규칙**: 바깥 호출은 `mut` 매개변수에만 `mut`를 명시해야 하며 비-`mut` 매개변수에는 `mut`를 붙일 수 없습니다. `mut` 함수나 `mut` 프로젝션 내부에서 전달할 때는 `mut`를 생략합니다.
- **중복 읽기 및 이중 `mut` 대여 금지**: 한 호출이나 활성 구간 안에서 같은 루트나 겹치는 인덱스에 대해 읽기와 `mut` 대여를 겹칠 수 없습니다. 읽기 전용 부분 표현식은 먼저 바인딩하고(`step(mut xs, xs.length)` 대신 `const n = xs.length`를 먼저 바인딩한 뒤 `step(mut xs, n)` 호출), `swap(mut a[i], mut a[j])` 같은 이중 대여나 `mut` 프로젝션이 살아 있는 동안 상위 컨테이너를 읽는 동작을 피하세요.
- **비탈출 경계**: `mut` 바인딩과 프로젝션은 `return`으로 반환하거나, 클로저(`.map`, `.parallelMap`, `async` 작업) 및 제너레이터 `yield`로 캡처하거나, `extern "c"` 매개변수에 사용할 수 없습니다.
- **순수 오케스트레이션 경계**: RX `<Call>`, `<Module>`, `<Loop>` 경계는 값 입력/값 출력만 허용하며 `mut` 매개변수가 있는 ZX 함수를 호출할 수 없습니다.

할당 수명은 호스트가 관리합니다. 리스트를 반환해도 아레나가 가비지 컬렉터로 이전되지는 않습니다. [호스트 통합](/docs/host-integration)으로 이어가세요.
