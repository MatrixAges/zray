경로는 모듈을 식별합니다. 임의의 별칭 레지스트리 없이도 가져오기를 이해할 수 있도록 파일 배치를 비즈니스 책임과 맞추세요.

### RX 서비스 경로

`Call.module`과 `Import.from`은 호출하는 모듈을 기준으로 `.rx` 모듈을 해석합니다(`.rx`를 생략하면 보완되므로 `./load`와 `load.rx`는 같은 형제 모듈을 가리킵니다). `Call.fn`, `Module.fn`, `Type.from`은 `.zx` 모듈을 해석하며(`.zx` 생략, `Call.fn`과 `Module.fn`에서는 `<module>.<exportName>`으로 이름 지정 내보내기도 참조 가능), `State.from`은 `.state.zx` 파일을 해석합니다.

모든 RX 경로 속성(`Call.module`, `Call.fn`, `Module.fn`, `Type.from`, `State.from`, `Import.from`)은 동일한 직교 경로 형식을 지원합니다:

| 형태                                                                 | RX 동작                                                       |
| -------------------------------------------------------------------- | ------------------------------------------------------------- |
| `users/load`, `./load`, `../shared/load`, `../../shared/load`        | 호출자 기준 0–2단계 상대 경로 모듈(소속 패키지 루트 내부)     |
| `..3/shared/load` (`..N/<subpath>`, `N >= 1`)                        | 소속 패키지 루트 내에서 `N`단계 상위 디렉터리로 이동하는 경로 |
| `^shared/load`, `^parent/shared/load`                                | 소속 패키지 루트 내 상위 디렉터리 앵커                        |
| `@/shared/load`                                                      | 소속 패키지 또는 프로젝트 루트                                |
| `@ops/double` (`@<name>/<subpath>`)                                  | 파일 내 `<Prefix>` 또는 `pkg.yaml`의 `prefixes` 경로 별칭     |
| `~acme/orders/create`, `orders/create` (`<pkg>/...`)                 | 스코프 패키지(`~scope/pkg`) 또는 일반 패키지 내보내기 경로    |
| `/users/load`                                                        | 절대 경로이므로 거부                                          |
| 소속 패키지 또는 프로젝트 루트를 벗어나는 경로                       | 거부                                                          |
| 역슬래시, 콜론(`std:`/`zig:`/`c:` 제외), 끝의 슬래시                 | 거부                                                          |
| 서비스로 지정한 `app.rx`, Gateway 파일, 또는 State 파일(`.state.zx`) | 거부                                                          |

`app.rx`는 예약된 파일명입니다. 중첩 디렉터리에서도 일반 모듈 이름으로 사용하지 마세요. 경로 정규화는 문자열 수준에서 이루어지며 파일시스템 심볼릭 링크를 해석하지 않습니다.

### 의존성 선언

```rx
<Module>
    <Prefix as="ops" from="@/shared/ops" />

    <Import from="shared/validate" />

    <Call module="orders/create" in={$in} />

    <Call fn="@ops/double" />

    <Return value={$ctx.double} />
</Module>
```

`<Prefix as="..." from="..." />`는 `<Module>` 맨 위(`<Type>`, `<State>`, `<Args>`, 실행 단계보다 앞)에 파일 범위의 컴파일 타임 경로 접두사를 선언합니다. `as`에는 `@`를 빼고 적으며 참조할 때는 `@<name>/<subpath>` 형태로 씁니다. `from`은 상대 경로, `..N/`, `^<dir>/`, `@/`, `pkg.yaml`의 `@<prefix>/`, 또는 외부 패키지 경로를 허용합니다(`std:`/`zig:`/`c:`나 같은 파일의 다른 `<Prefix>`는 불가). `pkg.yaml`의 `prefixes`를 가리는 이름이나 사용되지 않는 선언은 허용되지 않습니다.

`Import`는 그래프 간선을 선언합니다. 가져온 모듈을 실행하지 않으며 `as` 별칭도 없습니다. 서비스 호출은 자체 간선을 선언하므로 호출을 활성화하려고 중복 가져오기를 추가하지 마세요.

### ZX 가져오기

ZX 파일 가져오기는 `.zx` 확장자를 반드시 생략해야 합니다. `./calculate_quote`처럼 작성하며 확장자를 명시하면 오류가 발생합니다. 모든 모듈 지정자는 첫 문자로 직교 구분됩니다:

| 형태                                              | 의미 및 규칙                                                                                                                                                                                                                                                                                       |
| ------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `./...`, `../...`, `../../...`                    | 가져오는 파일 기준 0–2단계 상대 경로                                                                                                                                                                                                                                                               |
| `..N/<subpath>`                                   | 패키지 루트 안에서 `N`단계 상위 디렉터리로 이동(`N >= 1`, 선행 `0` 금지). `zxc format`은 3단계 이상의 원시 `../`를 `..N/`으로 접고 `..1/`/`..2/`를 `../`/`../../`로 펼치며, `zxc lint`는 3단계 이상의 원시 `../`를 `deep-relative-import`로 차단합니다                                             |
| `^<dir>/<subpath>`                                | 패키지 루트 내 상위 디렉터리 앵커. 상위 체인에 같은 이름의 디렉터리가 여럿이면 `ambiguous-ancestor-prefix` 오류가 발생하므로 `^<parent>/<dir>/<subpath>`처럼 부모 세그먼트로 구분합니다                                                                                                            |
| `@/<subpath>`                                     | 소속 패키지 또는 프로젝트 루트(프로젝트 설정이 없으면 CLI 작업 디렉터리)                                                                                                                                                                                                                           |
| `@<name>/<subpath>`                               | 파일 내 `import prefix <name> from "<base>"` 또는 `pkg.yaml`의 `prefixes: { "@<name>": "<dir>" }`로 정의된 경로 접두사. 일반 기본 가져오기 `import prefix from "./prefix"`는 그대로 유효합니다. `pkg.yaml` `prefixes` 가림(`prefix-shadow-conflict`)과 미사용 접두사(`unused-prefix`)는 거부됩니다 |
| `~<scope>/<pkg>[/<subpath>]`                      | 스코프 패키지 이름(기존 `@scope/pkg` 대체, `@`는 경로와 접두사 전용)                                                                                                                                                                                                                               |
| `<pkg>[/<subpath>]`, `std:`, `lib:`, `zig:`, `c:` | 일반 패키지, 표준 라이브러리 모듈, 라이브러리, 네이티브 인터페이스                                                                                                                                                                                                                                 |

```zx
import prefix ops from "@/pricing/ops"

import round from "~acme/math/round"

import applyDiscount from "@ops/discount"

import calculateQuote from "./calculate_quote"

import type { Money } from "./types"

export type Input = Money

export type Output = Money

export default function (in: Input): Output {
    return round(applyDiscount(calculateQuote(in)))
}
```

`zxc format`은 ZX 가져오기를 다섯 그룹으로 정렬합니다: 파일 내 `import prefix` 선언, 내장 모듈 및 외부 패키지(`std:`, `zig:`, `c:`, `~scope/pkg`, `<pkg>`), 패키지 내부 앵커(`@/`, `@<prefix>/`, `^<dir>/`), 상대 경로(`..N/`, `../../`, `../`, `./`), 그리고 `import type` 문(내부 하위 정렬 순서는 동일).

디렉터리의 배럴 파일 `index.zx`는 해당 디렉터리 하위 트리의 로컬 `./...` 모듈만 다시 내보낼 수 있으며, `../`, `..N/`, `^<dir>/`, `@/`, `@<prefix>/`, 또는 외부 패키지 재내보내기는 거부됩니다.

기본 함수는 실행 가능한 ZX 파일에서 가져옵니다. 공유 타입과 열거형은 타입 전용 파일에서 가져옵니다. 타입 전용 파일은 하나 이상의 타입이나 열거형을 내보내고 기본 함수가 없어야 합니다. 실행 모듈의 `Input` 내보내기를 공유 타입 모듈 대신 사용하지 마세요.

확장자가 없는 파일 참조에는 `.zx`만 추가되며 다른 언어 확장자는 찾지 않습니다. 패키지 이름과 `std:`, `lib:`, `zig:`, `c:` 가져오기는 각자의 모듈 해석 규칙을 따릅니다.

### 두 그래프 모두 순환 없이 유지하기

컴파일러는 사용하지 않는 가져오기를 포함하여 의존성을 검사합니다. 실행되지 않는 분기라도 순환 의존성을 허용하지 않습니다. 공통 작업을 하위 모듈로 옮기고 부모가 소유한 값을 입력으로 전달하세요.

[의존성 설계](/docs/keep-dependencies-acyclic)로 이어가세요.
