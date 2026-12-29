# Loki의 distroless 이미지에 /ready 검사에 필요한 정적 실행 파일만 추가한다.
FROM busybox:1.38.0-musl AS probe
FROM grafana/loki:3.7.11
COPY --from=probe /bin/busybox /bin/busybox
