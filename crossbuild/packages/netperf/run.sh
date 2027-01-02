#!/bin/sh
# 只启动本机回环服务端，控制端口被占用时退出，不连接已有服务。
set -eu
bin=$(CDPATH= cd -- "$(dirname -- "$0")/usr/bin" && pwd)
[ "$#" -gt 0 ] || set -- -t TCP_RR -l 1
for arg do
    case "$arg" in
        --) break ;;
        -h|--help) exec "$bin/netperf" -h ;;
        -H*|-p*|-6)
            echo "指定其他实例请直接使用 usr/bin/netperf" >&2
            exit 2 ;;
    esac
done
port=$((20000 + $$ % 40000))
log=$(mktemp /tmp/netperf.XXXXXXXX)
server=
cleanup() {
    if [ -n "$server" ]; then
        kill "$server" 2>/dev/null || :
        wait "$server" 2>/dev/null || :
    fi
    rm -f "$log"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
"$bin/netserver" -D -f -N -4 -L 127.0.0.1 -p "$port" >"$log" 2>&1 &
server=$!
i=0
until grep -q '^Starting netserver ' "$log"; do
    if ! kill -0 "$server" 2>/dev/null || [ "$i" -ge 100 ]; then
        cat "$log" >&2
        exit 1
    fi
    sleep 0.1
    i=$((i + 1))
done
"$bin/netperf" -4 -H 127.0.0.1 -p "$port" "$@"
