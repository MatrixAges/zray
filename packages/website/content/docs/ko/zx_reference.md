이 페이지는 구문과 동작을 간결하게 정리한 참조입니다. 완전한 함수는 [로직 작성](/docs/write-logic)에서 시작하세요.

### 파일 계약

| 파일 종류 | 내용                                                                  |
| --------- | --------------------------------------------------------------------- |
| 실행 파일 | 가져오기, 내보내는 타입/열거형(선택적 `Context` 포함), 기본 함수 하나 |
| 타입 전용 | 하나 이상의 내보내는 타입/열거형, 실행 가능한 기본 함수 없음          |

실행 진입점은 `Input`, `Output`, 매개변수 이름 `in`을 사용합니다. 기본 실행 함수는 선택적으로 `export type Context = { ... }`를 선언하고 두 번째 읽기 전용 객체 매개변수(`ctx: Context` 또는 구조 분해 `{ name }: Context`)를 받을 수 있습니다. `Context`는 객체 타입으로 해석되어야 하며 `mut`를 쓸 수 없고, `Seq` / `Cursor` 제너레이터와 `export extern "c"` 함수에서는 허용되지 않으며, 직접 `<Call>`이 아닌 RX `<Provider ... args={{ ... }}>`를 통해서만 전달됩니다. 가져온 실행 함수는 입력 값 하나를 받습니다. 함수 가져오기는 `camelCase`, 지역 값은 `snake_case`, 타입은 `PascalCase`를 사용합니다.

ZX는 세미콜론을 사용하지 않습니다. 코드에 명시적인 `;`를 쓰면 구문 오류가 발생합니다. 문장은 줄바꿈으로 구분하고 블록의 마지막 문장은 `}`로 끝낼 수 있습니다. 객체 타입의 필드는 쉼표 또는 줄바꿈으로 구분합니다. 문자열과 주석 안의 세미콜론은 일반 내용으로 유지됩니다.

### Provider 컨텍스트 매개변수

```zx
export type Input = string

export type Context = { prefix: string }

export type Output = string

export default function (in: Input, { prefix }: Context): Output {
    return `[${prefix}] ${in}`
}
```

### 값과 표현식

| 구문        | 지원 형태                                                                                                                                     |
| ----------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| 스칼라      | `void`, `boolean` / `bool`, `number` / `f64`, 정수 너비, `f32`, `f64`, `string`                                                               |
| 선택적 값   | `name?: T` 필드, 독립 타입 `T?`, `null`, `??`                                                                                                 |
| 컬렉션      | `T[]` / `Array<T>`, 튜플 `[T, U]`                                                                                                             |
| 구조화된 값 | 이름 있는 타입, 객체, 열거형                                                                                                                  |
| 컨텍스트    | `export type Context = { ... }`, `(in: Input, ctx: Context)` / `({ name }: Context)`(`<Provider args={{ ... }}>`에서 주입되는 읽기 전용 객체) |
| 분기        | `if`, 조기 `return`, 조건 표현식                                                                                                              |
| 바인딩      | `const`, 튜플 구조 분해, `_`로 버리기                                                                                                         |
| 가변 바인딩 | `mut name = place`, `mut bucket = m.get(k) ?? init`, `mut param: T`, `step(mut x)`                                                            |
| 불리언      | 단락 평가하는 `&&`와 `\|\|`(혼용 시 괄호 필수); 세로 `condition` 리스트 `( - a - and/or b )`                                                  |
| 문자열      | 바이트 동등성, 지원 스칼라 값의 템플릿 보간                                                                                                   |
| 복사        | `copy(value)`                                                                                                                                 |
| 변환        | 외부 값을 캡처하지 않는 `map`, `filter`, `reduce` 표현식 콜백                                                                                 |
| 조건 반복   | `loop(initial, { while, next })` 또는 `loop(initial, { while, do })`                                                                          |

일반 `for`, `while` 문은 지원하지 않습니다. `loop` 안의 `while` 규칙은 지원합니다. [컬렉션과 소유권](/docs/collections-and-ownership)을 참조하세요.

템플릿 본문의 실제 CR 및 CRLF 줄바꿈은 LF로 정규화됩니다. 명시적인 `\r` 이스케이프는 CR로 유지됩니다. LF, U+2028, U+2029는 보존되며 일반 문자열 규칙은 바뀌지 않습니다.

### 지원되지 않는 가정

`let`, `var`, `throw`, 일반 클로저, 사용자 정의 제네릭을 작성하지 마세요. 익숙한 구문이 TypeScript 호환성을 보장하지는 않습니다. 생성된 프로그램 아래에는 JavaScript 런타임이 없습니다.

### 기능

`zig:`와 `lib:` 가져오기는 호스트의 컴파일러 통합에서 명시적으로 외부 등록해야 합니다. 임의의 모듈 다운로드나 CLI를 통한 네이티브 함수 자동 접근이 아닙니다. State 연산도 호스트가 제공하는 컴파일 및 실행 문맥에 의존합니다.

### 런타임 의미

숫자 너비는 명시적으로 유지됩니다. 유효하지 않은 산술과 인덱싱은 런타임에 실패할 수 있습니다. 리스트 변경 연산은 입력 바인딩을 소비하고 갱신된 리스트를 반환합니다. 타입 검사 성공은 비즈니스 전제조건이나 호스트 트랜잭션 동작의 증명이 아닙니다.

상세 경계는 [타입과 값](/docs/types-and-values), [컬렉션과 소유권](/docs/collections-and-ownership), [현재 컴파일러 계약](https://github.com/MatrixAges/zray/blob/master/packages/compiler/README.md)을 읽으세요.

### 불리언 그룹화와 condition 리스트

`&&`와 `||`는 명시적 괄호 없이 섞어 쓸 수 없습니다(`??`, 비트 연산, 산술 연산과 같은 그룹화 규칙입니다). `a || (b && c)` 또는 `(a && b) || c`처럼 괄호로 묶거나, 이름 있는 `const` 바인딩 또는 `condition` 리스트 항목으로 분리하세요.

인라인 `&&`와 `||` 표현식은 한 줄에 유지해야 합니다(일반적으로 논리 항 최대 3개, `if (...)` 직접 조건은 최대 2개). 여러 논리 항이 포함된 표현식이 줄바꿈되는 경우(`=`, `:`, `=>`, `return`, `if (` 뒤에서 줄바꿈하는 경우 포함) 세로 `condition` 리스트 `( - a - and/or b )`로 작성하세요(`and`, `or`, `xor`, `nand`, `nor` 및 별칭 `&&`/`||` 지원, 위에서 아래로 왼쪽 결합 평가, `xor` 제외 단락 평가, 중첩 불가). 각 항목은 **60컬럼** 이내의 한 줄(논리 항 최대 3개)로 유지하고, 더 긴 항목은 별도의 이름 있는 `const` 바인딩으로 평탄화하세요. 단일 항 비교나 호출의 줄바꿈, 그리고 여러 줄 배열이나 호출 인수 안의 한 줄 항목은 계속 유효합니다.

`match { ... }` 표현식에서는 여러 항으로 이루어진 분기 조건이 줄바꿈되거나 **60컬럼**을 넘을 때 분기 안에서 인라인 `condition` 리스트 `( - a - and/or b ) => result`를 직접 사용할 수 있으며 권장됩니다. 줄바꿈되거나 60컬럼을 넘는 단일 항 분기, 그리고 60컬럼을 넘는 리스트 항목은 바깥 `const` 바인딩으로 평탄화하세요.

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

### match 표현식

match 표현식에는 두 형태가 있습니다. `match { ... }`는 완전한 불리언 조건으로 결과를 선택하고 `match value { ... }`는 대상 값으로 선택합니다. `=>` 오른쪽은 결과이며 `_`는 기본 분기입니다.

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

조건은 소스 순서대로 확인하며 선택된 결과만 평가합니다. 값 모드의 대상은 한 번만 평가하고 void가 아닌 스칼라 또는 열거형이어야 합니다. 마지막에 유일한 `_` 분기가 필요하며 후행 쉼표를 허용합니다. 결과 타입은 일치해야 합니다. `&&`와 `||`를 괄호 없이 섞어 쓰지 말고, 다항 분기 조건이 줄바꿈되거나 60컬럼을 넘으면 인라인 `condition` 리스트 `( - a - and/or b ) => result`를 사용하세요(줄바꿈되거나 60컬럼을 넘는 단일 항 분기와 60컬럼을 넘는 리스트 항목은 바깥 `const` 바인딩으로 평탄화합니다). 연쇄 비교와 객체/튜플 패턴 구조 분해는 지원하지 않습니다.

### 타입 지정 JSON (std:json)

`"std:json"`에서 `json`을 가져오면 `<T>` 타입 매개변수 없이 정적 타입 기반 JSON 디코딩과 인코딩을 사용할 수 있습니다. `json.decode(raw)`와 `json.tryDecode(raw)`는 `string` 또는 `u8[]` 입력을 받으며, 명시적 바인딩(`const value: Type = ...`), 함수 반환 타입 `Output`, 필드/인수의 기대 타입 또는 `const [err, value]: [_, Type] = try json.decode(raw)` 문맥에서 대상 타입을 정적으로 추론합니다. `json.tryDecode(raw)`는 선택적 대상 타입 `T?`가 필요하며 디코딩 실패 시 `null`을 반환합니다.

`json.encode(value)`는 압축된 JSON 문자열을 생성하고 `json.encodePretty({ value, indent })`는 들여쓰기가 적용된 JSON 문자열을 생성합니다(`indent`는 선택적 `u8` 또는 `u64`이며 기본값은 `2`, 최대값은 `16`으로 제한됩니다). 지원되는 타입은 스칼라(`bool`, 정수 너비, `f32`, `f64`, `string`), 선택적 값 `T?` 및 `name?: T`(필드 누락 또는 `null` 모두 `null`로 디코딩), 리스트 `T[]`, 고정 튜플 `[A, B]`, 객체/구조체(알 수 없는 필드는 건너뛰며 중복된 알려진 필드와 누락된 필수 필드는 거부), 유닛 열거형(변형 이름 문자열로 인코딩/디코딩), 태그드 유니온(유닛 변형은 문자열, 페이로드 변형은 단일 키 객체 `{"Variant": payload}`), `Map<string, V>`, 그리고 동적 하위 트리를 위한 `JsonValue` 탈출구입니다.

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
