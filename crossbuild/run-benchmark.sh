#!/bin/sh
# 无参数执行小规模示例，传参时原样交给程序。
set -eu
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
name=$(cat "$dir/NAME")
case "$name" in
    lmbench|npb|coremark-pro)
        case "$name" in
            lmbench)      [ "$#" -gt 0 ] || set -- lat_syscall null ;;
            npb)          [ "$#" -gt 0 ] || set -- npb-is-S ;;
            coremark-pro) [ "$#" -gt 0 ] || set -- core.exe -v1 -i1 -c1 ;;
        esac
        name=$1
        shift ;;
    dhrystone)  [ "$#" -gt 0 ] || set -- 2 ;;
    multichase) [ "$#" -gt 0 ] || set -- -m 4m -s 64 -n 2 ;;
    multiload)  [ "$#" -gt 0 ] || set -- -m 4m -t 1 -n 1 -l memcpy-libc ;;
    sysbench)   [ "$#" -gt 0 ] || set -- --test=memory --memory-total-size=16M run ;;
    circustent) [ "$#" -gt 0 ] || set -- -b RAND_ADD -m 1048576 -p 2 -i 1000 ;;
    git)        [ "$#" -gt 0 ] || set -- --version ;;
    lzbench)    [ "$#" -gt 0 ] || set -- -elz4 "$dir/sample.json" ;;
    simdjson|sonic-cpp) [ "$#" -gt 0 ] || set -- "$dir/sample.json" 1000 ;;
esac
exec "$dir/usr/bin/$name" "$@"
