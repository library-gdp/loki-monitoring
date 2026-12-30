# 공용 로그 모니터링

여러 서버의 로그를 한 조직에서 함께 검색하는 단일 서버 구성입니다. 앱 서버는 공통 라벨을 붙여 HTTPS로 전송합니다. Grafana는 Loki에서 라벨 값을 읽어 필터를 만들기 때문에 새 프로젝트나 서버를 중앙에 등록하거나 재배포할 필요가 없습니다.

중앙 서버를 설치할 때는 [환경 변수와 비밀값](#환경-변수와-비밀값)을 확인하세요. 이미 운영 중인 서버에 외부 서비스의 로그를 연결할 때는 [Alloy 연동 가이드](ALLOY.md)를 따르세요.

## 시작하기

Compose는 **Grafana와 Loki 두 서비스**를 외부 Docker 네트워크 `app-services`에 연결합니다. 두 서비스는 서버의 루프백에만 포트를 게시합니다. Grafana는 `127.0.0.1:16998`, Loki는 `127.0.0.1:38427`을 사용합니다. 사용자는 SSH 터널로 Grafana에 접속하고, 앱 서버는 외부 프록시에 HTTPS로 로그를 전송합니다.

Docker Engine, Compose 플러그인(`docker compose up --wait` 지원), Bash, OpenSSL, curl, jq가 필요합니다. 처음 설치할 때 중앙 서버의 저장소 루트에서 실행합니다.

```sh
docker network inspect app-services
# 외부 프록시 쪽에서도 네트워크를 아직 만들지 않았다면 한 번만 실행
# docker network create app-services

cp .env.example .env
```

`.env`에서 `GRAFANA_ADMIN_USER`를 확인한 뒤 다음 명령을 실행하세요.

```sh
./scripts/init-secrets.sh
docker compose config --quiet
docker compose up -d --build --wait --wait-timeout 180
docker compose ps
./scripts/smoke-test.sh
```

기존 설치에서는 `.env`와 `secrets/`를 유지합니다. 이전 버전의 `PUBLIC_HOST`와 `HTTPS_PORT`는 더 이상 사용하지 않습니다. 외부 프록시에서 Grafana로 전달하던 규칙을 제거하고 중앙 서버에서 `docker compose up -d --wait`로 포트 설정을 적용하세요. Loki 포트만 변경할 때는 `docker compose up -d --wait loki`를 실행합니다.

중지할 때는 `docker compose down`을 사용합니다. 외부 네트워크는 유지됩니다. **`down -v`는 로그와 Grafana DB가 든 볼륨까지 삭제합니다.**

## SSH 터널로 Grafana 접속

**내 PC**에서 `user@server`를 중앙 서버의 SSH 계정과 주소로 바꿔 실행합니다. 터널을 사용하는 동안 터미널을 열어 두세요.

```sh
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:16998:127.0.0.1:16998 user@server
```

브라우저에서 [http://localhost:16998](http://localhost:16998)을 엽니다. 관리자 계정은 `GRAFANA_ADMIN_USER`에 지정한 이름(예시 `monitor-admin`)이고 초기 비밀번호는 중앙 서버의 `secrets/grafana_admin_password`에 있습니다. 로그인 후 홈 또는 **Dashboards → Monitoring → 공용 로그 모니터링**에서 로그를 확인합니다.

## 외부 프록시 연결

```mermaid
flowchart LR
    A["앱 서버들 · 외부 Alloy"] -->|"HTTPS · Basic 인증 · POST push"| P
    U["내 PC · localhost:16998"] -->|"SSH 터널"| H["서버 · 127.0.0.1:16998"]
    subgraph N["Docker 네트워크 · app-services"]
        P["외부 프록시"]
        subgraph M["이 저장소의 Compose"]
            G["Grafana · 3000"] -->|"로그 조회"| L["Loki · 3100"]
        end
        P -->|"수집 전용"| L
    end
    H --> G
    S["서버 · 127.0.0.1:38427"] --> L
    L --> D[("loki-data")]
    G --> F[("grafana-data")]
```

외부 프록시를 `app-services`에 연결하고 로그 수집 전용 HTTPS 주소를 설정합니다. 인증서와 수집 계정은 외부 프록시에서 관리합니다. [컨테이너를 교체하면 IP가 바뀔 수 있으므로](https://docs.docker.com/compose/how-tos/networking/#updating-containers-on-the-network) 프록시가 Docker DNS에서 `loki`의 주소를 다시 조회하도록 설정하세요.

| 요청 | 대상 및 처리 |
|---|---|
| `POST /loki/api/v1/push` | 수집 전용 Basic 인증을 확인하고 `http://loki:3100/loki/api/v1/push`로 전달합니다. `Content-Type`과 `Content-Encoding`을 유지하고 인증 정보, 쿠키, 테넌트 헤더를 제거합니다. |
| 그 외 요청 | 다른 메서드, Loki 조회 및 관리 API, Grafana 화면과 API를 모두 차단합니다. |

Grafana의 기본 데이터 소스 `shared-loki`는 `http://loki:3100`에 직접 연결합니다. **Loki에 직접 접속하면 인증 없이 로그를 읽고 쓸 수 있습니다.** 현재 [단일 테넌트 구성](https://grafana.com/docs/loki/latest/operations/authentication/)(`auth_enabled: false`)에서는 서버의 로컬 프로세스가 `http://127.0.0.1:38427`로, `app-services`의 컨테이너가 `http://loki:3100`으로 접근할 수 있습니다. 이 네트워크의 컨테이너는 `grafana:3000`에도 접속할 수 있습니다.

Grafana는 익명 조회, 공개 가입, Basic 인증을 끕니다. 조회자는 **Viewer** 계정으로 초대합니다. 프로젝트 필터로 접근 권한을 제한할 수 없으므로 조회자는 모든 프로젝트의 로그를 볼 수 있고 수집 계정은 다른 프로젝트명으로도 전송할 수 있습니다.

## 환경 변수와 비밀값

### 중앙 서버의 `.env`

저장소 루트의 [`.env.example`](.env.example)을 `.env`로 복사하고 Grafana DB를 처음 만들 때 생성할 관리자 로그인 이름을 지정하세요. 기존 계정명은 이 값을 바꿔도 유지됩니다. 로그인 검사에도 이 이름을 사용하므로 실제 계정명과 일치시킵니다.

```dotenv
GRAFANA_ADMIN_USER=monitor-admin
```

필수 변수에 빈 값을 넣거나 값을 제공하지 않으면 [Compose 설정](compose.yaml) 검사가 실패합니다. [셸에 내보낸 변수가 `.env`보다 우선](https://docs.docker.com/compose/how-tos/environment-variables/variable-interpolation/)하므로 배포 전에 최종 값을 확인하세요. `GF_*` 변수는 Compose가 설정합니다.

```sh
docker compose config --format json | jq '.services.grafana.environment | {GF_SERVER_DOMAIN, GF_SERVER_ROOT_URL, GF_SECURITY_ADMIN_USER}'
```

[외부 HTTPS 검증](#외부-https-검증)에 쓰는 셸 변수와 [앱 서버의 Alloy 설정](ALLOY.md)은 중앙 서버의 `.env`에 넣지 않습니다.

### Grafana 비밀 파일

`./scripts/init-secrets.sh`는 아래 두 파일을 생성합니다. 기존 `secrets/`가 있으면 덮어쓰지 않고 종료하므로 처음 설치할 때만 실행합니다. [Compose secrets](https://docs.docker.com/compose/how-tos/use-secrets/)로 Grafana에 읽기 전용 마운트합니다. 호스트에서 디렉터리 권한은 `0700`, 두 파일은 컨테이너 사용자가 읽을 수 있게 `0444`로 유지합니다. 실제 인증 정보와 `.env`는 Git에서 제외합니다.

| `secrets/` 파일 | 사용처와 관리 |
|---|---|
| `grafana_admin_password` | 초기 관리자 비밀번호. 기존 DB의 비밀번호는 파일 변경만으로 바뀌지 않습니다. Grafana에서 비밀번호를 변경한 뒤에는 `GRAFANA_PASSWORD_FILE`로 검사에 사용할 새 비밀번호 파일을 지정할 수 있습니다. |
| `grafana_secret_key` | Grafana의 저장된 비밀값 암호화 키. 볼륨 복원 시에도 같은 키가 필요합니다. 임의로 다시 만들지 마세요. |

## 외부 Alloy 연동과 신규 서버 연결

Alloy는 각 앱 서버에 배포합니다. [ALLOY.md](ALLOY.md)에서 파일 로그 또는 Docker 표준 출력을 수집하는 Compose 예제, 프록시 인증 설정, Grafana에서 전송 결과를 확인하는 방법을 안내합니다.

앱 서버의 `LOKI_PUSH_URL`에 외부 프록시의 전송 주소(예시 `https://logs.example.org/loki/api/v1/push`)를 지정합니다. `PUSH_USER`에 수집 전용 Basic 인증 계정명을 넣고 비밀번호는 파일로 제공합니다. 아래 네 라벨에 모두 값을 넣고 `filename`, `job` 등 다른 인덱스 라벨은 제거하세요.

| 앱 서버 변수 | 인덱스 라벨 | 예시 | 기준 |
|---|---|---|---|
| `LOG_ENVIRONMENT` | `environment` | `prod` | 배포 환경 |
| `LOG_PROJECT` | `project` | `docs-hunter` | 조직 안에서 구분되는 프로젝트 이름 |
| `LOG_SERVICE_NAME` | `service_name` | `worker` | 프로젝트 안에서 일관된 서비스 이름 |
| `LOG_HOST` | `host` | `server-01` | 서버를 구분하는 안정적인 이름 |

Loki의 `enforced_labels`로 공통 라벨을 요구하고, 자동 서비스명 추론을 끕니다. [Loki 3.7.11의 라벨 검사](https://github.com/grafana/loki/blob/v3.7.11/pkg/distributor/validator.go)는 `service_name`을 개수에서 빼므로 `max_label_names_per_series: 3`으로 나머지 세 라벨만 허용합니다. 버전 변경 시 스모크 테스트로 이 동작을 다시 확인합니다.

JSON 한 줄이나 일반 텍스트 한 줄을 그대로 보낼 수 있습니다. `jobId`, `requestId`, trace ID처럼 값의 종류가 많은 필드는 본문 또는 구조화 메타데이터로 전달합니다. 인덱스에 넣으면 [로그 스트림 수가 급증](https://grafana.com/docs/loki/latest/get-started/labels/cardinality/)합니다. HTTP API로 직접 테스트할 때는 [push 형식](https://grafana.com/docs/loki/latest/reference/loki-http-api/#post-lokiapiv1push)에 따라 타임스탬프를 Unix 나노초 **문자열**로 보냅니다. 성공 응답은 `204`입니다.

### 조회 방법

필터는 **environment → project → service_name → host** 순서입니다. 각 선택은 앞선 모든 선택을 반영하며 다중 선택과 **All**을 지원합니다. 전체 선택에는 빈 값과 일치하지 않는 `.+`를 사용합니다. **본문 검색**은 대소문자를 구분하며 다섯 패널에 함께 적용됩니다. 백틱은 검색 문자열의 구분자이므로 백틱 자체는 Explore에서 큰따옴표로 감싼 LogQL 문자열로 검색합니다.

- 선택한 기간의 전체 건수와 구간별 추이를 확인합니다. 프로젝트별 및 서비스별 막대는 선택한 전체 기간의 합계입니다. 같은 이름의 서비스도 `프로젝트 / 서비스`로 나뉩니다.
- 실시간 로그 패널은 기본 5초마다 최근 1,000줄을 갱신합니다. 연속 수신이 필요하면 **Explore → Loki → Live**를 사용합니다. 기간을 넓힐 때는 자동 갱신 주기도 늘리세요.
- Explore에서 JSON 필드를 검색할 때는 조회 시점에만 파싱합니다. 예를 들어 다음 쿼리는 JSON 파싱에 성공한 줄에서 요청 ID를 찾습니다.

```logql
{environment="prod", project="docs-hunter", service_name="worker"} | json | __error__="" | requestId="example-id"
```

일반 텍스트와 JSON을 함께 찾으려면 본문 검색을 사용합니다.

```logql
{environment="prod", host="server-01"} |= "example-id"
```

## 검증과 운영

```sh
docker compose ps
docker compose logs --tail=100 loki grafana
./scripts/smoke-test.sh
```

기본 검사는 두 컨테이너의 상태와 루프백 포트 바인딩을 확인합니다. 서버에서 Grafana의 `/api/health`와 Loki의 `http://127.0.0.1:38427/ready`를 호출하고, Grafana 컨테이너에서도 `http://loki:3100/ready`에 접속합니다. `./scripts/smoke-test.sh --recreate`는 두 컨테이너를 재생성하고 연결을 다시 확인합니다. 서비스가 일시 중단되므로 정비 시간에만 실행하세요.

두 서비스는 `unless-stopped`로 재시작합니다. Loki는 `/ready`, Grafana는 `/api/health`의 DB 상태를 검사합니다. Docker는 실행 중인 프로세스가 `unhealthy`로 표시되는 것만으로 재시작하지 않습니다.

Grafana 13.4.1과 Loki 3.7.11을 사용합니다. `local/loki-with-probe:3.7.11`은 [Dockerfile](loki/Dockerfile)에서 공식 Loki 이미지에 상태 검사에 쓸 BusyBox 1.38.0-musl 실행 파일을 추가해 빌드합니다. Loki 설정만 따로 검사하려면 빌드 후 `docker compose run --rm --no-deps loki -config.file=/etc/loki/loki.yaml -verify-config=true`를 실행합니다.

### 외부 HTTPS 검증

외부 프록시를 설정한 후 중앙 서버에서 실행합니다. [검증 스크립트](scripts/smoke-test.sh)는 Alloy와 같은 HTTPS 주소로 로그를 보내고 `http://localhost:16998`에서 Grafana에 로그인해 조회합니다. 아래 변수는 실행하는 셸에서 전달하세요.

```sh
export LOKI_PUSH_URL=https://logs.example.org/loki/api/v1/push
PUSH_PASSWORD_FILE=/path/to/push-password ./scripts/smoke-test.sh

# 수집 계정명, 사설 CA, 현재 관리자 비밀번호 파일을 함께 지정하는 예
PUSH_USER=log-writer PUSH_PASSWORD_FILE=/path/to/push-password \
  SMOKE_CA_FILE=/path/to/ca.crt GRAFANA_PASSWORD_FILE=/path/to/admin-password \
  ./scripts/smoke-test.sh
```

| 셸 변수 | 생략 시 | 지정할 값 |
|---|---|---|
| `PUSH_PASSWORD_FILE` | HTTPS 검사 생략 | 외부 프록시의 **수집 계정** 비밀번호를 담은 파일 경로입니다. |
| `LOKI_PUSH_URL` | HTTPS 검사 시 필수 | 앱 서버의 Alloy에서 사용하는 전체 전송 주소입니다. 끝에 `/loki/api/v1/push`를 포함합니다. |
| `PUSH_USER` | `log-writer` | 프록시에서 발급한 수집 전용 Basic 인증 사용자 이름입니다. Alloy가 쓰는 계정으로 검사할 수 있습니다. |
| `SMOKE_CA_FILE` | 시스템 신뢰 저장소 사용 | 프록시가 사설 인증서를 사용하면 해당 인증서를 검증할 CA 인증서 파일 경로를 지정합니다. |
| `GRAFANA_PASSWORD_FILE` | `secrets/grafana_admin_password` | Grafana의 `GRAFANA_ADMIN_USER` 계정으로 로그인할 때 사용할 **현재 비밀번호** 파일 경로입니다. |

파일 경로는 검사를 실행하는 호스트 기준입니다. 상대 경로는 저장소 루트에서 해석합니다. 비밀번호 파일에는 해당 비밀번호만 한 줄로 저장합니다.

HTTPS 검사는 무인증·오인증 전송, 수집 계정의 조회·삭제, Grafana를 통한 쓰기·삭제, 라벨 누락과 추가를 차단하는지 확인합니다. 매번 `smoke-alpha`와 `smoke-beta`에 같은 서비스명 `worker`로 JSON과 일반 텍스트를 한 건씩 기록합니다. Grafana 로그인 후 데이터 소스와 대시보드를 확인하고 두 프로젝트의 로그를 분리해 조회합니다. 대시보드에서 `environment=smoke`로 확인할 수 있습니다. 테스트 로그는 일반 보존 정책에 따라 만료됩니다.

HTTPS 검사에 `--recreate`를 함께 사용하면 컨테이너 교체 후 기존 로그인 세션으로 앞서 전송한 로그를 다시 조회합니다. 볼륨과 외부 프록시는 유지됩니다.

| 증상 | 먼저 확인할 항목 |
|---|---|
| `localhost:16998` 접속 실패 | 서버에서 `docker compose port grafana 3000`이 `127.0.0.1:16998`을 출력하는지, PC에서 SSH 터널이 실행 중인지 확인합니다. |
| TLS 검증 실패 | 외부 프록시의 DNS 이름·포트, 인증서 SAN 및 만료일, 중간 인증서, 클라이언트 CA |
| 전송 `401`, `403`, `405` | 외부 프록시의 Basic 인증, 정확한 push 주소, POST 메서드 |
| 전송 `400`, `413`, `429` | 네 라벨, 시각과 본문 형식, 외부 프록시 요청 크기 제한, Loki 수집 한도와 재시도 |
| 필터가 비어 있거나 로그가 보이지 않음 | 시간 범위, 상위 필터와 검색어, 로그 전송 결과, 데이터 소스 상태 |
| 재배포 후 두 서비스가 정상인데 `502` 발생 | 프록시 로그의 대상 IP와 현재 컨테이너 IP를 비교합니다. 이전 IP를 사용 중이면 프록시의 DNS 캐시를 갱신하고 서비스 이름을 주기적으로 다시 조회하도록 설정합니다. |
| `502` 또는 `unhealthy` | `docker network inspect app-services`, 프록시의 서비스 이름 해석, `docker compose ps`, 서비스 로그, 시크릿 읽기 권한과 디스크 여유 공간 |

### 데이터 보존과 백업

- Loki는 단일 바이너리(`target: all`), 복제 수 1, TSDB v13, 24시간 인덱스를 사용합니다. `loki-data` 볼륨의 `/loki` 아래에 청크, 인덱스, WAL, Compactor 작업 파일과 삭제 마커를 보관합니다.
- [Compactor 보존 정책](https://grafana.com/docs/loki/latest/operations/storage/retention/)은 336시간(14일)입니다. Compactor가 만료된 청크의 인덱스 참조를 제거하고, 2시간 지연 뒤 백그라운드 작업이 파일을 삭제합니다. 주기적인 처리와 지연 때문에 14일 정각에 파일이 바로 사라지지는 않습니다. `deletion_mode: disabled`는 수동 삭제 API를 끕니다.
- `grafana-data`의 `/var/lib/grafana`에는 사용자, 세션, 설정을 담은 SQLite DB가 유지됩니다. 데이터 소스와 대시보드 원본은 `grafana/provisioning/`과 `grafana/dashboards/`에 있습니다. 변경은 저장소에 반영합니다.
- 단일 서버와 볼륨은 호스트 장애에 대비한 복제본을 제공하지 않습니다. 디스크 사용량과 수집 실패를 감시하고, 정비 시간에 서비스를 정지한 후 두 볼륨의 일관된 스냅샷과 암호화 키를 별도로 백업하세요. 같은 Compose 프로젝트 이름으로 볼륨을 복원한 뒤 스모크 테스트를 실행합니다.

### S3 호환 저장소로 전환할 때

기존 `schema_config.configs`의 filesystem 항목과 로컬 볼륨을 유지합니다. `storage_config`에 S3 호환 엔드포인트와 버킷을 설정하고, Loki에 해당 저장소로 나갈 네트워크 경로와 최소 권한의 인증 정보를 제공합니다.

[스키마 전환 지침](https://grafana.com/docs/loki/latest/operations/storage/schema/)에 따라 미래의 UTC 날짜로 `object_store: s3`인 TSDB v13 항목을 **추가**합니다. Compactor의 `delete_request_store`와 버킷 삭제 권한을 검토하고 버킷 수명 주기는 Loki 보존 기간보다 길게 설정합니다. 전환 이전 로그는 자동 복사되지 않습니다. 이전 데이터의 만료와 양쪽 기간의 조회를 확인할 때까지 filesystem 설정을 유지합니다. WAL과 Compactor 작업 디렉터리에는 계속 영속 디스크가 필요합니다.
