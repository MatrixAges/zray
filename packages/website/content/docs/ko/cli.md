CLI는 ZX/RX 모듈 컴파일, 포맷 및 정적 검사, 패키지 관리, 형식 검증, 하드웨어 커널 생성을 수행합니다. 저장소에서 빌드해 `zig-out/bin/zxc`를 얻거나 `PATH`에 추가해 `zxc`를 바로 실행할 수 있습니다.

### 컴파일 및 빌드

```sh
zxc packages/cli/examples/quote.zx --out /tmp/quote.zig
zxc build main.rx --out ./app
zxc build pkg.yaml --mode lib --out ./dist/pkg
zxc build main.rx --host node --out addon.node
zxc build main.rx --out ./app --watch --run -- --port 8080
```

| 명령                | 용도                                                                                                                                    |
| ------------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `zxc <source>`      | 진입 `.zx` 또는 `.rx` 모듈에서 Zig 소스 생성（`--out`）                                                                                 |
| `zxc build <input>` | 실행 파일, Node 애드온（`--host node`）, 또는 라이브러리（`--mode lib`）빌드（`--target`, `--cpu`, `--optimize`, `--watch --run` 지원） |

### 포맷, 린트 및 검사

```sh
zxc format packages/cli/examples/quote.zx --write
zxc lint pkg.yaml --semantic --report-unreferenced
zxc check src --check-ownership
zxc check-rx --entry main.rx --project pkg.yaml
zxc report-unreferenced --reports comp.json cli=cli.json --fail-on-findings
```

| 명령                      | 용도                                                                                                                                    |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `zxc format`              | `.zx`, `.rx`, 설정 파일 포맷（`--check`, `--write`, `--kind`）                                                                          |
| `zxc lint`                | 단일 파일, 설정, 의미 그래프（`--semantic`）, 워크스페이스（`--workspace`）검사                                                         |
| `zxc check`               | 소유권, 복사 경고, 미참조 코드를 포함해 `.zx`/`.rx` 파일과 디렉터리 검사                                                                |
| `zxc check-rx`            | RX 모듈 또는 `--entry` 기반 RX/Gateway/State 프로젝트 검증                                                                              |
| `zxc map`                 | 모듈 경로, 내보낸 시그니처(`--sig`), 의존성과 부수 효과(`--deps`) 목록 표시. `--json`으로 JSON 출력                                     |
| `zxc show`                | 모듈 정보를 확인하고 `--callers`로 호출 위치 검색. `--json`으로 JSON 출력                                                               |
| `zxc profile`             | 생성된 Zig 코드의 복사, 메모리 할당, 경계 검사 횟수를 정적으로 집계(`--static`). `--compare`로 기준값과 비교하고 `--json`으로 JSON 출력 |
| `zxc test`                | 변경에 따라 영향받는 테스트를 분류, 캐시 및 실행（`--changed`, `--since`, `--classify-only`, `--json`）                                 |
| `zxc report-unreferenced` | 여러 패키지의 미참조 코드 JSON 리포트 병합                                                                                              |

### 형식 검증 및 하드웨어

| 명령         | 용도                                                                  |
| ------------ | --------------------------------------------------------------------- |
| `zxc verify` | 모듈 또는 `pkg.yaml`에 대한 SMT 형식 검증 실행（`--solver`, `--out`） |
| `zxc fpga`   | ZX 소스에서 SystemVerilog 생성（`--out`, 선택적 `--clocked`）         |

### 패키지 관리

`zxc pkg`로 매니페스트, 락파일, 워크스페이스, 인덱스 해석을 관리합니다:

- `zxc pkg init` — 새 `pkg.yaml` 매니페스트 생성
- `zxc pkg install` — 의존성 해결 및 `pkg.lock.json` 갱신
- `zxc pkg inspect` — 매니페스트 메타데이터를 JSON으로 출력
- `zxc pkg workspace` — 워크스페이스 멤버와 구성 확인
- `zxc pkg graph` — 해석된 의존성 그래프 출력
- `zxc pkg index` — 인덱스 내 패키지 목록 확인
- `zxc pkg resolve` — 인덱스에서 버전 범위 해석

스코프 패키지는 `pkg.yaml`의 `name`, `dependencies`, 그리고 `workspace:~scope/pkg@^1.0.0` 같은 `workspace:` 지정에서 `~scope/pkg` 형식을 사용합니다(`@`는 경로 접두사 전용입니다). 또한 `pkg.yaml`의 `prefixes`에 패키지 수준 경로 별칭(예: `"@ops": shared/ops`)을 정의해 모듈에서 `@ops/<subpath>`로 가져올 수 있습니다.

### 내장 도움말과 경로 해석

모든 계층에서 `--help` 또는 `-h`（`zxc --help`, `zxc build --help`, `zxc pkg --help`, `zxc pkg init --help`）로 옵션과 규칙을 확인할 수 있습니다.

상대 가져오기(`./`, `../`, `../../`)와 숫자 상위 이동 경로(`..N/`)는 소속 패키지 루트 내에서 가져오는 파일을 기준으로 해석됩니다. 상위 디렉터리 앵커(`^<dir>/`), `@/` 패키지 루트 경로, `@<prefix>/` 별칭은 소속 패키지 루트(프로젝트 설정이 없으면 CLI 작업 디렉터리)를 기준으로 해석되며, 스코프 외부 패키지는 `~scope/pkg`를 사용합니다. 로컬과 자동화에서 같은 의미를 유지하도록 프로젝트 루트에서 실행하세요.

[진단](/docs/troubleshooting) 또는 [Zig 호스트 통합](/docs/host-integration)으로 이어가세요.
