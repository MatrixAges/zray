ZX는 리스트 변환과 소유권을 드러냅니다. 입력 컬렉션은 빌린 데이터로 취급하세요. 값을 소비하는 연산에 소유한 값이 필요하면 복제하세요.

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

`map`과 `filter`는 인수 하나의 콜백을 받습니다. `reduce`는 인수 두 개의 콜백과 명시적인 누산 초깃값을 받습니다. 콜백 본문은 표현식이며 외부 값이나 Store 핸들을 캡처할 수 없습니다. 가져온 함수는 호출할 수 있습니다.

### 상태에 따라 반복하기

`loop`는 초기 상태와 인라인 규칙을 받아 같은 타입의 최종 상태를 반환합니다. `while`이 먼저 상태를 검사하고 조건이 참이면 `next`가 상태를 갱신합니다.

```typescript
const result = loop(initial, {
    while: state => state.remaining > 0,
    next: state => {
        state.remaining -= 1
        state.processed += 1
    }
})
```

`next` 대신 `do`를 사용하면 먼저 한 번 갱신한 뒤 갱신된 상태를 검사합니다. 두 규칙을 동시에 지정할 수는 없습니다. 조건은 `bool`을 반환하고 단계는 갱신 블록으로 작성해야 합니다. 블록 안에서 지역 `const`, `if`, `switch`를 사용할 수 있지만 `return`이나 Store 쓰기는 허용되지 않습니다.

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

소비 연산 뒤에는 이전 리스트 바인딩을 다시 사용하지 마세요. 다른 분기를 위해 원본을 보존해야 한다면 소유권이 갈라지는 지점에서 복제하세요.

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

할당 수명은 호스트가 관리합니다. 리스트를 반환해도 아레나가 가비지 컬렉터로 이전되지는 않습니다. [호스트 통합](/docs/host-integration)으로 이어가세요.
