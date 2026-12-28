상태는 컴파일러와 호스트 사이의 명시적인 경계입니다. Store 선언은 데이터를 기술하며, 실행 중인 호스트가 읽기, 변경, 커밋 방식을 구현해야 합니다.

### 세 계층 구분

| 계층           | 책임                                     |
| -------------- | ---------------------------------------- |
| RX Store 선언  | 객체와 필드 기술                         |
| ZX 컴파일 문맥 | 핸들과 허용된 접근 등록                  |
| 실행 호스트    | 값, 수명, 동시성, 영속성, 커밋 동작 제공 |

현재 저장소는 RX Store 파일을 ZX 실행 문맥에 자동으로 연결하지 않습니다. 이름이 같다고 사용 가능한 기능이 생긴다고 가정하지 마세요.

### 기능을 의도적으로 제공하기

호스트 통합은 `compileWithContext` 또는 프로젝트 컴파일 문맥을 통해 Store 기능을 등록합니다. 읽기와 쓰기 권한은 독립적입니다. 생성된 상태 사용 진입점은 아레나와 입력 외에 호스트 문맥도 받습니다.

명령줄 컴파일러는 Store XML 파일에서 애플리케이션별 핸들을 추론할 수 없습니다. 해당 핸들이 필요한 컴파일에는 컴파일러 통합 API를 사용하세요.

### 상태를 쓰기 전에 커밋 의미 정의하기

각 연산에서 어떤 값들이 일관된 스냅샷을 이루는지, 어느 버전을 검사하는지, 경쟁 업데이트가 먼저 성공하면 어떻게 처리하는지 정하세요. 잠금, 버전, 영속성, 객체 간 원자적 반영은 호스트의 책임입니다.

컴파일러 검사는 트랜잭션 관리자가 아닙니다. 연산 하나가 두 객체를 갱신할 때 호스트가 각각 독립적으로 쓰면 부분 상태가 노출될 수 있습니다.

### 순수 계산 분리하기

상태가 필요 없는 계산에는 타입이 있는 입력과 출력을 우선하세요. 필요한 스냅샷을 순수 ZX 함수에 전달한 뒤, 호스트가 커밋 정책에 따라 결과를 적용하게 하세요. 직접 기능 접근이 필요한 곳에만 Store 접근을 도입하세요.

### Provider를 통한 범위 지정 래핑 계층

RX 오케스트레이션에서 컨테이너 형태의 `<Provider ...> ... </Provider>`는 감싼 단계에 범위를 한정해 바인딩을 적용하며, `</Provider>`를 벗어나면 바깥 바인딩을 자동으로 복원합니다. 하위 호환성을 위해 자기 닫힘 `<Provider ... />`도 계속 지원되며, 선언 지점부터 둘러싼 블록의 끝까지 적용됩니다.

- **전체 기능 교체 대 단일 메서드 재정의**: `capability="cap"`은 기능 전체를 교체하며, 호출되는 모든 메서드를 `with` 모듈이 구현해야 합니다. `capability="cap.method"`는 일치하는 ZX 함수(또는 해당 메서드를 내보내는 모듈)로 메서드 하나만 재정의하고 나머지 메서드는 바깥 계층으로 위임합니다.
- **일관된 `with` 중첩과 차단 의미론**: 안쪽 `<Provider>`는 항상 바깥 계층을 덮어씁니다. `with` 구현이 같은 기능을 다시 호출하면 바깥 계층으로 연결되어 양파 껍질처럼 중첩됩니다(하위 모듈 경계에서도 동일). `with` 구현이 해당 기능을 호출하지 않으면 바깥 계층을 차단하고 완전히 대체합니다.
- **`args`와 읽기 전용 `Context` 주입**: `<Provider capability="..." with="..." args={{ ... }}>`는 정적 상수나 동적 `$in`, `$ctx`, `$state` 표현식을 받아 대체 ZX 함수의 두 번째 읽기 전용 객체 매개변수 `(in: Input, ctx: Context)` 또는 `(in: Input, { name }: Context)`로 전달하며, 기존 `Input` 시그니처는 그대로 유지됩니다.
- **`</Provider>` 경계를 넘는 투명한 `$ctx.*` 데이터 흐름**: `<Provider>`는 별도의 변수 스코프를 만들지 않으므로, 블록 내부에서 생성된 `$ctx.<step>` 결과는 `</Provider>` 이후에도 그대로 참조할 수 있습니다.

```zx
import log from "std:log"

export type Input = string

export type Context = { name: string }

export type Output = void

export default function (in: Input, { name }: Context): Output {
    log.error(`[${name}] ${in}`)
}
```

```rx
<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="./tag_error" args={{ name: "api" }}>
        <Provider capability="logger.error" with="./tag_error" args={{ name: "db" }}>
            <Call fn="./log_connected" in={$in} />
        </Provider>

        <Call fn="./log_connected" in={$in} />
    </Provider>

    <Call fn="./log_connected" in={$in} />
</Module>
```

구조 어휘는 [Gateway와 Store 선언](/docs/gateway-and-store), 구현 한계는 [기능](/docs/capabilities)을 읽으세요.
