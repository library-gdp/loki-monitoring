# 외부 서비스 로그를 Grafana Alloy로 보내기

[중앙 서버의 Compose](compose.yaml)는 Loki와 Grafana만 실행합니다. 앱 서버에 Alloy를 설치하고 외부 프록시로 첫 로그를 보내면 [공용 로그 모니터링 대시보드](grafana/dashboards/shared-logs.json)에서 새 프로젝트와 서버를 선택할 수 있습니다. 중앙 서버를 다시 배포할 필요는 없습니다.

이 가이드는 **앱 서버에서 한 서비스**를 연결하는 예입니다. Docker Compose로 Alloy를 실행하고, 로그 입력은 **파일** 또는 **Docker 표준 출력** 중 하나를 선택합니다. 이미 Alloy를 운영 중이면 수집 대상과 `forward_to`를 확인한 뒤 아래 설정을 기존 구성에 합치세요.

## 1. 전송과 조회에 필요한 정보

| 용도 | 접속 주소 예시 | 필요한 계정 |
|---|---|---|
| 앱 서버에서 로그 전송 | `https://logs.example.org/loki/api/v1/push` | 외부 프록시의 수집 전용 Basic 인증 계정 |
| 내 PC에서 로그 조회 | [SSH 터널](README.md#ssh-터널로-grafana-접속)을 연 뒤 `http://localhost:16998` | 중앙 서버 SSH 계정과 Grafana 조회 계정(Viewer) |

중앙 서버 관리자는 [외부 프록시](README.md#외부-프록시-연결)에서 인증된 `POST /loki/api/v1/push`만 Loki로 전달하고, Grafana 화면과 API, Loki 조회·관리 API는 차단합니다. 앱 서버에는 **전체 전송 주소, 수집 계정명, 수집 비밀번호**를 전달합니다. Grafana 관리자 비밀번호나 암호화 키는 공유하지 않습니다.

앱 서버에서 프록시 도메인의 DNS 조회, HTTPS 연결, 인증서 신뢰, 시스템 시각 동기화를 확인하세요. **Alloy 전송에는 SSH 터널이 필요 없습니다.**

Loki는 중앙 서버의 루프백 `127.0.0.1:38427`에만 포트를 게시합니다. `http://loki:3100`은 중앙 Docker 네트워크 `app-services`의 내부 주소입니다. 앱 서버의 Alloy는 외부 프록시의 HTTPS 주소로 로그를 전송합니다. 단일 테넌트 구성이므로 `tenant_id`나 `X-Scope-OrgID`를 지정하지 않습니다.

## 2. 앱 서버 환경 변수와 비밀번호

앱 서버에 Alloy 전용 디렉터리를 만들고 그곳으로 이동하세요. 이 디렉터리의 `.env`에 아래 여섯 변수를 설정합니다. [중앙 서버의 `.env`](README.md#환경-변수와-비밀값)에는 `GRAFANA_ADMIN_USER`만 설정합니다.

```dotenv
LOKI_PUSH_URL=https://logs.example.org/loki/api/v1/push
PUSH_USER=log-writer
LOG_ENVIRONMENT=prod
LOG_PROJECT=docs-hunter
LOG_SERVICE_NAME=worker
LOG_HOST=server-01
```

| 필수 변수 | 용도 |
|---|---|
| `LOKI_PUSH_URL` | 외부 프록시의 전체 HTTPS 주소입니다. 포트가 8443이면 `https://logs.example.org:8443/loki/api/v1/push`를 씁니다. 끝에 슬래시나 쿼리 문자열을 붙이지 않습니다. |
| `PUSH_USER` | 프록시에서 발급한 수집 계정 이름입니다. |
| `LOG_ENVIRONMENT` | `environment` 라벨입니다. `prod`, `staging`처럼 배포 환경을 구분합니다. |
| `LOG_PROJECT` | `project` 라벨입니다. 조직 내에서 프로젝트를 구분하는 이름을 씁니다. |
| `LOG_SERVICE_NAME` | `service_name` 라벨입니다. 같은 역할의 인스턴스에는 같은 서비스 이름을 씁니다. |
| `LOG_HOST` | `host` 라벨입니다. 서버마다 다른 고정 이름을 씁니다. 컨테이너를 교체해도 유지하세요. |

비밀 저장소에서 받은 수집 비밀번호 한 줄을 `secrets/push-password`에 넣습니다. 예를 들어 배포 도구가 제공한 파일을 다음과 같이 복사합니다.

```sh
mkdir -p secrets
chmod 700 secrets
install -m 600 /path/to/push-password secrets/push-password
```

Alloy가 파일을 읽을 수 있어야 합니다. `.env`, `secrets/`, 로그 파일은 앱 저장소의 Git 추적 대상에서 제외하세요. 공용 Grafana의 조회자는 모든 프로젝트의 로그를 볼 수 있으므로 토큰과 개인정보는 기록 전에 마스킹합니다.

## 3. Alloy 실행 환경

같은 디렉터리에 `compose.yaml`을 저장합니다. 기본 예제는 앱이 호스트의 `./logs/app.log`에 한 줄씩 쓰는 경우입니다. 실제 로그가 `/srv/worker/logs/app.log`라면 `./logs` 대신 `/srv/worker/logs`를 마운트합니다. Docker 표준 출력을 쓰는 경우에는 [4단계](#4-로그-수집과-전송-설정)의 대체 설정을 적용하세요.

```yaml
services:
  alloy:
    image: grafana/alloy:v1.23.0
    restart: unless-stopped
    command:
      - run
      - --disable-reporting
      - --storage.path=/var/lib/alloy/data
      - /etc/alloy/config.alloy
    environment:
      LOKI_PUSH_URL: ${LOKI_PUSH_URL:?LOKI_PUSH_URL is required}
      PUSH_USER: ${PUSH_USER:?PUSH_USER is required}
      LOG_ENVIRONMENT: ${LOG_ENVIRONMENT:?LOG_ENVIRONMENT is required}
      LOG_PROJECT: ${LOG_PROJECT:?LOG_PROJECT is required}
      LOG_SERVICE_NAME: ${LOG_SERVICE_NAME:?LOG_SERVICE_NAME is required}
      LOG_HOST: ${LOG_HOST:?LOG_HOST is required}
    secrets:
      - push-password
    volumes:
      - ./config.alloy:/etc/alloy/config.alloy:ro
      - ./logs:/var/log/app:ro
      - alloy-data:/var/lib/alloy/data

secrets:
  push-password:
    file: ./secrets/push-password

volumes:
  alloy-data:
```

Compose가 여섯 변수를 컨테이너로 전달하고, Alloy가 [`sys.env`](https://grafana.com/docs/alloy/latest/reference/stdlib/sys/)로 읽습니다. 비밀번호는 [Compose secret](https://docs.docker.com/compose/how-tos/use-secrets/)으로 마운트합니다. `alloy-data`에는 마지막으로 읽은 위치가 저장되므로 재배포할 때도 볼륨을 유지하세요.

## 4. 로그 수집과 전송 설정

### 파일 로그

`config.alloy`를 아래와 같이 작성합니다. [`loki.source.file`](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.source.file/)의 `__path__`는 **컨테이너 안에서 보이는 절대 경로**입니다. 일반 텍스트와 한 줄짜리 JSON 모두 그대로 전송합니다.

```alloy
loki.source.file "app" {
  targets = [{
    __path__     = "/var/log/app/app.log",
    environment  = sys.env("LOG_ENVIRONMENT"),
    project      = sys.env("LOG_PROJECT"),
    service_name = sys.env("LOG_SERVICE_NAME"),
    host         = sys.env("LOG_HOST"),
  }]
  tail_from_end = true
  forward_to    = [loki.relabel.shared.receiver]
}

loki.relabel "shared" {
  rule {
    action = "labelkeep"
    regex  = "environment|project|service_name|host"
  }
  forward_to = [loki.write.shared.receiver]
}

loki.write "shared" {
  endpoint {
    url = sys.env("LOKI_PUSH_URL")

    basic_auth {
      username      = sys.env("PUSH_USER")
      password_file = "/run/secrets/push-password"
    }
  }
}
```

- `tail_from_end = true`는 저장된 읽기 위치가 없을 때 파일 끝에서 시작합니다. 기존 내용까지 처음부터 수집하려면 최초 실행 전에 `false`로 바꾸세요.
- [중앙 서버의 Loki 설정](loki/loki.yaml)에서는 서비스명을 자동으로 추론하지 않습니다. `environment`, `project`, `service_name`, `host` 네 라벨에 모두 값을 지정하세요. 추가 인덱스 라벨은 허용하지 않으므로 [`loki.relabel`](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.relabel/)의 `labelkeep`으로 `filename` 등을 제거합니다. 요청 ID와 작업 ID는 본문에 남기세요.
- 사설 CA를 사용하면 `volumes`에 `- ./ca.crt:/etc/alloy/ca.crt:ro`를 추가하고 [`loki.write`](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.write/)의 `endpoint` 안에 `basic_auth`와 같은 깊이로 `tls_config { ca_file = "/etc/alloy/ca.crt" }`를 추가합니다.

### Docker 표준 출력과 표준 오류

앱이 Docker Compose로 실행되고 `docker compose logs worker`에서 로그를 볼 수 있으면 이 방식을 사용할 수 있습니다. **파일 입력과 동시에 사용하면 같은 로그가 중복될 수 있습니다.**

1. 앱의 Compose 디렉터리에서 `docker compose ps --format '{{.Project}} {{.Service}}'`로 프로젝트명과 서비스명을 확인합니다. 예제에서는 각각 `docs-hunter`, `worker`입니다. 대시보드에 표시할 이름과 다르면 아래 `filter`의 값만 실제 Compose 이름에 맞게 바꿉니다. 예를 들어 Compose 프로젝트명이 `backend`라면 첫 번째 항목을 `"com.docker.compose.project=backend",`로 바꿉니다.
2. Alloy의 `compose.yaml`에서 `- ./logs:/var/log/app:ro`를 `- /var/run/docker.sock:/var/run/docker.sock:ro`로 교체합니다. 소켓에 접근하면 [Docker 데몬을 제어할 권한](https://docs.docker.com/engine/security/#docker-daemon-attack-surface)이 생깁니다. `:ro`도 API 호출을 조회 전용으로 제한하지 않습니다. 소켓 접근을 허용할 수 없는 서버에서는 파일 방식을 사용하세요.
3. `config.alloy`의 **`loki.source.file "app"` 블록만** 아래 두 블록으로 교체합니다. `loki.relabel`과 `loki.write`는 유지합니다.

```alloy
discovery.docker "app" {
  host = "unix:///var/run/docker.sock"

  filter {
    name = "label"
    values = [
      "com.docker.compose.project=" + sys.env("LOG_PROJECT"),
      "com.docker.compose.service=" + sys.env("LOG_SERVICE_NAME"),
    ]
  }
}

loki.source.docker "app" {
  host    = "unix:///var/run/docker.sock"
  targets = discovery.docker.app.targets
  labels  = {
    environment  = sys.env("LOG_ENVIRONMENT"),
    project      = sys.env("LOG_PROJECT"),
    service_name = sys.env("LOG_SERVICE_NAME"),
    host         = sys.env("LOG_HOST"),
  }
  forward_to = [loki.relabel.shared.receiver]
}
```

[`discovery.docker`](https://grafana.com/docs/alloy/latest/reference/components/discovery/discovery.docker/)가 두 조건에 맞는 컨테이너를 찾고 [`loki.source.docker`](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.source.docker/)가 로그를 읽습니다. 다른 서비스도 수집하려면 해당 서비스의 검색 조건과 `service_name`을 따로 지정해 같은 `loki.relabel.shared.receiver`로 전달합니다.

## 5. 설정 검사와 실행

앱 서버의 **Alloy 전용 디렉터리**에서 실행합니다. 파일 방식으로 처음 시험할 때는 `mkdir -p logs && touch logs/app.log`로 빈 파일을 먼저 준비합니다. 이미 운영 중인 앱이라면 실제 로그 경로와 읽기 권한을 확인하세요.

```sh
docker compose config --quiet
docker compose run --rm --no-deps alloy validate /etc/alloy/config.alloy
docker compose up -d --force-recreate alloy
docker compose ps
docker compose logs --tail=100 alloy
```

[`alloy validate`](https://grafana.com/docs/alloy/latest/reference/cli/validate/)는 설정을 검사합니다. 실제 전송 여부는 다음 단계에서 확인합니다. 설정 파일, 환경 변수 또는 비밀번호를 교체했다면 위 명령으로 다시 검사하고 Alloy 컨테이너를 재생성합니다.

## 6. Grafana에서 수집 확인

### 앱 서버에서 테스트 로그 남기기

**파일 방식**은 Alloy 로그에서 `start tailing file`과 대상 경로를 확인한 뒤 앱이 쓰는 파일에 새 줄을 추가합니다. 아래 명령은 예제 경로에서 실행합니다.

```sh
marker="alloy-check-$(date +%s)"
printf '{"message":"%s"}\n' "$marker" >> ./logs/app.log
printf '%s\n' "$marker"
```

**Docker 방식**은 Alloy 로그에서 `starting tailing container`를 확인한 뒤 앱에 요청을 보내 표준 출력에 고유한 요청 ID를 남깁니다. 앱의 Compose 디렉터리에서 `docker compose logs --tail=50 worker`로 같은 ID가 보이는지 확인하세요.

### 내 PC에서 SSH 터널로 조회하기

Grafana는 중앙 서버의 `127.0.0.1:16998`에만 포트를 게시합니다. **내 PC**에서 `user@server`를 중앙 서버의 SSH 계정과 주소로 바꿔 실행하고, 조회하는 동안 터미널을 열어 두세요.

```sh
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:16998:127.0.0.1:16998 user@server
```

1. 브라우저에서 [http://localhost:16998](http://localhost:16998)을 열고 **Grafana 조회 계정**으로 로그인합니다. 수집 계정은 외부 프록시 전송에만 사용합니다.
2. 홈 또는 **Dashboards → Monitoring → 공용 로그 모니터링**에서 시간 범위를 최근 15분으로 설정하고 새로고침합니다.
3. **environment → project → service_name → host** 순서로 `prod` → `docs-hunter` → `worker` → `server-01`을 선택합니다. 실제 설정에 맞게 값을 바꾸세요.
4. **본문 검색**에 위에서 출력한 전체 문자열이나 요청 ID를 대소문자까지 그대로 넣고 **실시간 로그**에서 원문을 확인합니다. 같은 시간대에 다른 서비스가 남긴 고유한 ID로 바꾸면 결과가 없어야 합니다.

Explore 권한이 있으면 **Explore → Loki**에서 다음 LogQL로도 확인할 수 있습니다. 라벨 값과 검색어는 실제 전송한 값으로 바꾸세요.

```logql
{environment="prod", project="docs-hunter", service_name="worker", host="server-01"} |= "alloy-check-"
```

조회 결과에는 Loki가 감지한 `detected_level` 같은 [구조화 메타데이터](https://grafana.com/docs/loki/latest/get-started/labels/structured-metadata/)도 보일 수 있습니다. Alloy에서 별도 인덱스 라벨을 추가할 필요는 없습니다.

## 로그가 보이지 않을 때

먼저 앱의 원본 로그와 `docker compose logs --tail=100 alloy`를 확인하세요. 프록시에서 `POST /loki/api/v1/push` 응답이 `204`이면 Loki가 전송을 수락했습니다.

| 증상 | 확인할 항목 |
|---|---|
| 파일을 읽지 않음 | 호스트 디렉터리와 `__path__`가 가리키는 파일이 같은지, 읽기 권한과 줄바꿈이 있는지 확인합니다. `tail_from_end = true`라면 수집 시작 후 새 줄을 씁니다. |
| Docker 수집 대상이 없음 | 소켓 경로와 접근 권한을 확인합니다. [Docker 입력 설정](#docker-표준-출력과-표준-오류)의 두 필터 값이 앱의 Compose 프로젝트명과 서비스명에 일치하는지 확인합니다. |
| `x509` 또는 연결 실패 | 도메인, 포트, 방화벽, 인증서 이름과 체인, Alloy 컨테이너의 CA 파일 경로를 확인합니다. |
| 전송 시 `401`, `403`, `404`, `405` | `LOKI_PUSH_URL`의 경로, 프록시의 POST 허용 규칙, 수집 계정명과 비밀번호 파일을 확인합니다. 브라우저에서 전송 주소를 열면 `GET` 요청이 차단되는 것이 정상입니다. |
| 전송 시 `400` | 네 라벨의 누락·빈 값, 추가 라벨, 서버 시각을 확인합니다. 전송 경로가 `loki.relabel`을 거쳐야 합니다. |
| 전송 시 `413`, `429` | 프록시의 요청 크기 제한과 Loki의 수집량 제한을 확인합니다. |
| 전송 시 `502` | 중앙 서버에서 프록시와 Loki가 `app-services`에 연결되어 있는지, 프록시가 `loki`를 현재 컨테이너 IP로 해석하는지 확인합니다. |
| `localhost:16998` 접속 실패 | 내 PC의 SSH 터널이 열려 있는지 확인합니다. 중앙 서버의 저장소 루트에서 `docker compose port grafana 3000`의 결과가 `127.0.0.1:16998`인지 확인합니다. |
| `204` 이후 검색 결과가 없음 | Grafana의 시간 범위를 넓히고 네 필터를 **All**로 바꾼 뒤 **본문 검색**을 비우고 새로고침합니다. |

중앙 서버 관리자는 저장소 루트에서 [외부 HTTPS 검증](README.md#외부-https-검증)으로 전송과 조회를 함께 점검할 수 있습니다. `LOKI_PUSH_URL`과 `PUSH_USER`는 Alloy와 같은 값을 쓰고, `PUSH_PASSWORD_FILE`에는 **중앙 서버**의 수집 비밀번호 파일 경로를 지정합니다. 이 경로를 생략하면 [검증 스크립트](scripts/smoke-test.sh)가 외부 전송 검사를 건너뜁니다.

```sh
LOKI_PUSH_URL=https://logs.example.org/loki/api/v1/push \
  PUSH_USER=log-writer PUSH_PASSWORD_FILE=/path/to/push-password \
  ./scripts/smoke-test.sh
```
