#!/usr/bin/env bash
# LOKI_PUSH_URL과 PUSH_PASSWORD_FILE을 지정하면 외부 수집 경로도 검사한다.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

fail() { echo "FAIL: $*" >&2; exit 1; }
mode=${1:-}
[[ $# -le 1 && ( -z "$mode" || "$mode" == --recreate ) ]] || fail 'Usage: scripts/smoke-test.sh [--recreate]'
for cmd in docker jq curl; do
  command -v "$cmd" >/dev/null || fail "Missing: $cmd"
done
docker compose config --quiet
config=$(docker compose config --format json)
grafana_port=16998
grafana="http://localhost:$grafana_port"
loki_port=38427
loki="http://127.0.0.1:$loki_port"
jq -e --arg grafana "$grafana" --arg grafana_port "$grafana_port" --arg loki_port "$loki_port" '
  def loopback($host_port; $container_port):
    .ports | length == 1 and
    (.[0] | .host_ip == "127.0.0.1" and .published == $host_port and .target == $container_port and .protocol == "tcp");
  (.services | keys) == ["grafana", "loki"] and
  .networks["app-services"].external and .networks["app-services"].name == "app-services" and
  all(.services[]; .networks | has("app-services")) and
  (.services.loki | loopback($loki_port; 3100)) and
  .services.grafana.environment.GF_SERVER_ROOT_URL == ($grafana + "/") and
  (.services.grafana | loopback($grafana_port; 3000))' \
  <<<"$config" >/dev/null || fail "Expected app-services with Grafana at $grafana and Loki at $loki on loopback only"

healthy() {
  local service id
  for service in loki grafana; do
    id=$(docker compose ps -q "$service")
    docker inspect "$id" | jq -e '.[0] | .State.Health.Status == "healthy" and
      (.NetworkSettings.Networks | has("app-services"))' >/dev/null ||
      fail "$service is not healthy on app-services"
  done
  [[ $(docker compose port loki 3100) == "127.0.0.1:$loki_port" ]] || fail 'Loki loopback binding'
  [[ $(docker compose port grafana 3000) == "127.0.0.1:$grafana_port" ]] || fail 'Grafana loopback binding'
  curl -q --noproxy '*' -fsS --max-time 10 -o /dev/null "$loki/ready" ||
    fail "Cannot reach Loki at $loki"
  curl -q --noproxy '*' -fsS --max-time 10 "$grafana/api/health" | jq -e '.database == "ok"' >/dev/null ||
    fail "Cannot reach Grafana at $grafana"
  docker compose exec -T grafana wget -qO /dev/null http://loki:3100/ready ||
    fail 'Grafana cannot reach Loki'
}

recreate() {
  local before after id
  before=$(docker compose ps -q loki grafana)
  docker compose up -d --force-recreate --wait --wait-timeout 180
  healthy
  after=$(docker compose ps -q loki grafana)
  for id in $before; do
    if grep -Fxq "$id" <<<"$after"; then fail "Container was not recreated: $id"; fi
  done
  echo 'PASS  Recreated Grafana and Loki on app-services'
}

healthy
echo "PASS  $loki/ready"
echo "PASS  $grafana → Grafana → Loki on app-services"

if [[ -z "${PUSH_PASSWORD_FILE:-}" ]]; then
  if [[ "$mode" == --recreate ]]; then recreate; fi
  echo 'SKIP  External HTTPS checks (set LOKI_PUSH_URL and PUSH_PASSWORD_FILE to enable)'
  exit 0
fi
command -v openssl >/dev/null || fail 'Missing: openssl'
[[ ${LOKI_PUSH_URL:-} =~ ^https://[^/@?#]+/loki/api/v1/push$ ]] || fail 'Expected LOKI_PUSH_URL=https://host[:port]/loki/api/v1/push'
push=/loki/api/v1/push
proxy=${LOKI_PUSH_URL%"$push"}
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
admin=$(jq -er '.services.grafana.environment.GF_SECURITY_ADMIN_USER' <<<"$config")
admin_file=${GRAFANA_PASSWORD_FILE:-secrets/grafana_admin_password}
writer=${PUSH_USER:-log-writer}
writer_file=$PUSH_PASSWORD_FILE
[[ -s "$admin_file" && -s "$writer_file" ]] || fail 'Missing password files'
http=(curl -q --proto '=http,https' --noproxy localhost --show-error --silent --max-time 30)
if [[ -n "${SMOKE_CA_FILE:-}" ]]; then
  http+=(--cacert "$SMOKE_CA_FILE")
fi

# 비밀번호, 인증 헤더, 세션 쿠키는 프로세스 인자나 출력에 노출하지 않는다.
{
  printf 'Authorization: Basic '
  { printf '%s:' "$writer"; tr -d '\r\n' < "$writer_file"; } | openssl base64 -A
  printf '\n'
} > "$tmp/authorization"
push_auth=(-H "@$tmp/authorization")
session=(-b "$tmp/cookies")
json=(-H 'Content-Type: application/json')
ds=$grafana/api/datasources/proxy/uid/shared-loki

request() {
  local expected=$1 method=$2 url=$3 status
  shift 3
  status=$("${http[@]}" -o "$tmp/body" -w '%{http_code}' -X "$method" "$url" "$@") ||
    fail "Could not reach $method $url"
  [[ " $expected " == *" $status "* ]] || fail "$method $url expected $expected, got $status"
}

denied='401 403 404 405'
request "$denied" POST "$LOKI_PUSH_URL" -d '{}'
request "$denied" POST "$LOKI_PUSH_URL" -u "$writer:wrong-password" -d '{}'
request "$denied" GET "$LOKI_PUSH_URL" "${push_auth[@]}"
request "$denied" GET "$proxy/loki/api/v1/query_range" "${push_auth[@]}"
request "$denied" GET "$proxy/loki/api/v1/labels" "${push_auth[@]}"
request "$denied" POST "$proxy/loki/api/v1/delete" "${push_auth[@]}" -d '{}'
request "$denied" DELETE "$proxy/loki/api/v1/delete" "${push_auth[@]}"
request "$denied" GET "$proxy/api/datasources/proxy/uid/shared-loki/loki/api/v1/labels" "${push_auth[@]}"
request "$denied" GET "$proxy/login"
request 401 GET "$grafana/api/user"
echo 'PASS  Anonymous, invalid and out-of-scope requests denied'

jq -n --arg user "$admin" --rawfile password "$admin_file" \
  '{user:$user,password:($password|rtrimstr("\n"))}' |
  request 200 POST "$grafana/login" "${json[@]}" -c "$tmp/cookies" --data-binary @-
request 200 GET "$grafana/api/datasources/uid/shared-loki" "${session[@]}"
jq -e '.type=="loki" and .access=="proxy" and .url=="http://loki:3100" and .isDefault' "$tmp/body" >/dev/null || fail 'Data source'
request 200 GET "$grafana/api/datasources/uid/shared-loki/health" "${session[@]}"
jq -e '.status=="OK"' "$tmp/body" >/dev/null || fail 'Loki data source health'
request 200 GET "$grafana/api/dashboards/uid/shared-logs" "${session[@]}"
jq -e '.meta.provisioned and (.dashboard.panels|length==5) and
  ([.dashboard.panels[]|select(.type=="bargauge" and .options.reduceOptions.values)]|length==2) and
  ([.dashboard.templating.list[]|select(.includeAll)|.name]==["environment","project","service_name","host"])' \
  "$tmp/body" >/dev/null || fail 'Dashboard'
request "$denied" POST "$grafana$push" "${session[@]}" -d '{}'
request "$denied" POST "$ds$push" "${session[@]}" -d '{}'
request "$denied" POST "$ds/loki/api/v1/delete" "${session[@]}" -d '{}'
echo 'PASS  Grafana login, provisioning and read-only access'

# 매 실행의 식별자는 본문에만 저장하여 스트림 수가 늘어나지 않게 한다.
now=$(date +%s)
marker="smoke-$now-$$"
jq -nc --arg ts "${now}000000000" --arg marker "$marker" '
  def stream($project; $host; $line):
    {stream:{environment:"smoke", project:$project, service_name:"worker", host:$host},
     values:[[$ts,$line]]};
  {streams:[
    stream("smoke-alpha"; "smoke-01"; ({requestId:$marker, message:"JSON log"}|tojson)),
    stream("smoke-beta"; "smoke-02"; ("plain text jobId=" + $marker))
  ]}' > "$tmp/batch"
for invalid in 'del(.host)' 'del(.service_name)' '.requestId="invalid"'; do
  jq "del(.streams[1]) | .streams[0].stream |= ($invalid)" "$tmp/batch" |
    request 400 POST "$LOKI_PUSH_URL" "${push_auth[@]}" "${json[@]}" --data-binary @-
done
echo 'PASS  Missing and extra index labels rejected'
request 204 POST "$LOKI_PUSH_URL" "${push_auth[@]}" "${json[@]}" --data-binary "@$tmp/batch"
echo "PASS  Ingested JSON and plain text ($marker)"

check_logs() {
  local project host format attempt selector
  for project in smoke-alpha smoke-beta; do
    if [[ "$project" == smoke-alpha ]]; then
      host=smoke-01; format=json
    else
      host=smoke-02; format=text
    fi
    selector="{environment=\"smoke\",project=\"$project\",service_name=\"worker\"}"
    for attempt in {1..15}; do
      request 200 GET "$ds/loki/api/v1/query_range" "${session[@]}" -G \
        --data-urlencode "query=$selector |= \"$marker\"" \
        --data-urlencode "start=$((now-10))000000000" --data-urlencode "end=$(($(date +%s)+1))000000000"
      if jq -e --arg p "$project" --arg h "$host" --arg m "$marker" --arg f "$format" '
        .status=="success" and (.data.result|length==1) and
        (.data.result[0] |
          .stream.project==$p and .stream.service_name=="worker" and .stream.host==$h and
          .stream.environment=="smoke" and .stream.requestId==null and .stream.jobId==null and
          (.values|length==1) and
          (.values[0][1] | if $f=="json" then (fromjson.requestId==$m) else .=="plain text jobId="+$m end))' \
          "$tmp/body" >/dev/null; then
        break
      fi
      [[ "$attempt" != 15 ]] || fail "Expected only $project / worker / $host"
      sleep 2
    done
    request 200 GET "$ds/loki/api/v1/label/host/values" "${session[@]}" -G --data-urlencode "query=$selector"
    jq -e --arg h "$host" '.data == [$h]' "$tmp/body" >/dev/null || fail "Host filter: $project"
  done
  echo 'PASS  Grafana returned the correct worker logs for both projects'
}

check_logs
if [[ "$mode" == --recreate ]]; then
  recreate
  # 새로 로그인하거나 로그를 다시 보내지 않고 기존 상태를 검증한다.
  request 200 GET "$grafana/api/user" "${session[@]}"
  check_logs
  echo 'PASS  Grafana session and Loki data persisted'
fi
