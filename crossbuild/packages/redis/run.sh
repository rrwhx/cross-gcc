#!/bin/sh
# 每次压测只连接本次启动的实例，不开放 TCP 端口，不保存数据。
set -eu
bin=$(CDPATH= cd -- "$(dirname -- "$0")/usr/bin" && pwd)
[ "$#" -gt 0 ] || set -- -q -n 10000 -c 32 -t set,get
for arg do
    case "$arg" in
        --help) exec "$bin/redis-benchmark" --help ;;
        -h|-p|-s|-u|--cluster)
            echo "指定其他实例请直接使用 usr/bin/redis-benchmark" >&2
            exit 2 ;;
    esac
done

tmp=$(mktemp -d /tmp/redis-bench.XXXXXXXX)
socket=$tmp/redis.sock
server=
cleanup() {
    if [ -n "$server" ]; then
        kill "$server" 2>/dev/null || :
        wait "$server" 2>/dev/null || :
    fi
    rm -f "$socket" "$tmp/server.log"
    rmdir "$tmp"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
"$bin/redis-server" --port 0 --unixsocket "$socket" --unixsocketperm 700 \
    --dir "$tmp" --save '' --appendonly no >"$tmp/server.log" 2>&1 &
server=$!
i=0
until [ -S "$socket" ] && [ "$("$bin/redis-cli" -s "$socket" ping 2>/dev/null)" = PONG ]; do
    if ! kill -0 "$server" 2>/dev/null || [ "$i" -ge 100 ]; then
        cat "$tmp/server.log" >&2
        exit 1
    fi
    sleep 0.1
    i=$((i + 1))
done
"$bin/redis-benchmark" -s "$socket" "$@"
