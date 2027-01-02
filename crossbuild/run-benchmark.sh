#!/bin/sh
# 无参数执行小规模示例，传参时原样交给程序。
set -eu
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
name=$(cat "$dir/NAME")
case "$name" in
    lmbench|npb|coremark-pro|glibc-bench|openblas-bench|isa-l-bench)
        case "$name" in
            glibc-bench)    [ "$#" -gt 0 ] || set -- bench-strlen ;;
            openblas-bench) [ "$#" -gt 0 ] || set -- openblas-bench-dgemm 64 256 64 ;;
            isa-l-bench)    [ "$#" -gt 0 ] || set -- erasure_code_perf -k 4 -p 2 -e 1 -s 64K ;;
            lmbench)      [ "$#" -gt 0 ] || set -- lat_syscall null ;;
            npb)          [ "$#" -gt 0 ] || set -- npb-is-S ;;
            coremark-pro) [ "$#" -gt 0 ] || set -- core.exe -v1 -i1 -c1 ;;
        esac
        name=$1
        shift ;;
    7zip)       name=7zz; [ "$#" -gt 0 ] || set -- b 1 -mmt1 -md18 ;;
    fftw-bench) [ "$#" -gt 0 ] || set -- -s icf1024 ;;
    openssl-speed)
        [ "$#" -gt 0 ] || set -- -seconds 1 -bytes 1024 -evp sha256
        exec "$dir/usr/bin/openssl" speed "$@" ;;
    dhrystone)  [ "$#" -gt 0 ] || set -- 2 ;;
    multichase) [ "$#" -gt 0 ] || set -- -m 4m -s 64 -n 2 ;;
    multiload)  [ "$#" -gt 0 ] || set -- -m 4m -t 1 -n 1 -l memcpy-libc ;;
    unixbench)  [ "$#" -gt 0 ] || set -- -c 1 -i 1 -b pipe ;;
    sysbench)   [ "$#" -gt 0 ] || set -- --test=memory --memory-total-size=16M run ;;
    circustent) [ "$#" -gt 0 ] || set -- -b RAND_ADD -m 1048576 -p 2 -i 1000 ;;
    git)        [ "$#" -gt 0 ] || set -- --version ;;
    lzbench)    [ "$#" -gt 0 ] || set -- -elz4 "$dir/sample.json" ;;
    simdjson|sonic-cpp) [ "$#" -gt 0 ] || set -- "$dir/sample.json" 1000 ;;
esac
exec "$dir/usr/bin/$name" "$@"
