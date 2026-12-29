#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

if [[ $# -ne 0 ]]; then
  echo 'Usage: scripts/init-secrets.sh' >&2
  exit 2
fi
command -v openssl >/dev/null || { echo 'Missing: openssl' >&2; exit 1; }

# 이미 배포한 인증 정보는 덮어쓰지 않는다.
mkdir -m 700 secrets || { echo 'secrets/ already exists or cannot be created.' >&2; exit 1; }
cd secrets
openssl rand -hex 24 > grafana_admin_password
openssl rand -hex 32 > grafana_secret_key

# Compose 파일 시크릿은 호스트 권한을 유지한다. 상위 디렉터리는 소유자만 접근한다.
chmod 0444 grafana_admin_password grafana_secret_key
