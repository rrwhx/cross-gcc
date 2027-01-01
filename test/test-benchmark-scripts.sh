#!/usr/bin/env bash
# 用同一批发布的 x86_64 运行时核验解压后的脚本，失败时阻止发布。
set -euo pipefail
if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    echo "用法: test-benchmark-scripts.sh DIR（将 node、jsc、d8、python3 加入 PATH）"
    exit 0
fi
dir=$(realpath "${1:?请指定解压后的脚本包目录}")
run="$dir/run.sh"
grep -F "node-$(node --version).tar.xz" "$dir/VERSIONS.txt"
for engine in node jsc d8; do
    timeout 300 "$run" octane "$engine"
done
for name in buffers es events path url zlib; do
    timeout 60 "$run" node "$name" --test
done
for engine in jsc d8; do
    for name in cdjs hash-map gaussian-blur; do
        timeout 120 "$run" jetstream3 "$engine" "$name" | grep 'Overall Score'
    done
done
timeout 60 "$run" pybench -b '^CompareIntegers$' --debug-single-value
for name in nbody richards fannkuch nqueens spectral_norm; do
    timeout 60 "$run" pyperformance "$name" --debug-single-value
done
