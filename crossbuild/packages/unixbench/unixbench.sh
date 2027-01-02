#!/bin/sh
# 已在构建机上完成 make programs。执行前检查本包的工具和数据，避免在目标机上重新编译。
set -eu
cd "$(dirname "$0")/../libexec/unixbench"
export UB_BINDIR="$PWD/bin"
for prog in arithoh register short int long float double hanoi syscall context1 pipe \
            spawn execl dhry2 dhry2reg looper fstime whetstone-double multi.sh tst.sh; do
    [ -x "bin/$prog" ] || { echo "缺少 UnixBench 程序: $prog" >&2; exit 1; }
done
for data in bin/index.base bin/unixbench.logo testdir/sort.src testdir/large.txt testdir/cctest.c testdir/dc.dat; do
    [ -s "$data" ] || { echo "缺少 UnixBench 测试数据: $data" >&2; exit 1; }
done
export MAKE=true
exec perl ./Run "$@"
