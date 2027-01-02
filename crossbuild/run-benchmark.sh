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
    sqlite-bench) [ "$#" -gt 0 ] || set -- --memdb --size 5 --testset main ;;
    hackbench)    [ "$#" -gt 0 ] || set -- -T -g 2 -f 10 -l 1000 ;;
    fio|iozone)
        if [ "$#" -eq 0 ]; then
            # 测当前文件系统。默认只写本次创建的文件，显式参数直接交给上游。
            tmp=$(mktemp -d "./$name.XXXXXXXX")
            trap 'rm -f "$tmp/data" && rmdir "$tmp"' EXIT
            trap 'exit 1' HUP INT TERM
            if [ "$name" = fio ]; then
                set -- --name=global --filename="$tmp/data" --size=32M --ioengine=psync --eta=never \
                    --name=seqwrite --rw=write --bs=1M \
                    --name=seqread --rw=read --bs=1M --stonewall \
                    --name=randrw --rw=randrw --bs=4k --rwmixread=70 --stonewall
            else
                set -- -i 0 -i 1 -i 2 -s 32m -r 4k -f "$tmp/data"
            fi
            "$dir/usr/bin/$name" "$@"
            exit
        fi ;;
    unixbench)  [ "$#" -gt 0 ] || set -- -c 1 -i 1 -b pipe ;;
    sysbench)   [ "$#" -gt 0 ] || set -- --test=memory --memory-total-size=16M run ;;
    circustent) [ "$#" -gt 0 ] || set -- -b RAND_ADD -m 1048576 -p 2 -i 1000 ;;
    git)        [ "$#" -gt 0 ] || set -- --version ;;
    lzbench)    [ "$#" -gt 0 ] || set -- -elz4 "$dir/sample.json" ;;
    simdjson|sonic-cpp) [ "$#" -gt 0 ] || set -- "$dir/sample.json" 1000 ;;
esac
exec "$dir/usr/bin/$name" "$@"
