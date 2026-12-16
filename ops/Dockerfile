# ops コンテナ: 日次バックアップと監視を行う（ops/bin/ops-loop.sh）。
# pg_dump はサーバーと同じメジャーバージョン（17）を使う。
ARG RCLONE_IMAGE=docker.io/rclone/rclone:1.76.1
ARG POSTGRES_CLIENT_IMAGE=docker.io/library/postgres:17.12-alpine3.25

FROM ${RCLONE_IMAGE} AS rclone

FROM ${POSTGRES_CLIENT_IMAGE}
RUN apk add --no-cache bash coreutils curl findutils jq tzdata
COPY --from=rclone /usr/local/bin/rclone /usr/local/bin/rclone
COPY bin/ /opt/ops/bin/
ENTRYPOINT []
CMD ["/opt/ops/bin/ops-loop.sh"]
