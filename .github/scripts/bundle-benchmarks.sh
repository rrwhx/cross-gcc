#!/usr/bin/env bash
# 在独立目录里汇集单包，仅打 tar，不重复压缩。
set -euo pipefail
target=$1
src=$2
dest=$3
name=benchmarks-$target
mkdir -p "$dest" "$src/$name"
files=()
while read -r pkg; do
    file="$pkg-$target.tar.gz"
    tar -xOzf "$src/$file" "$pkg-$target/VERSIONS.txt"
    mv "$src/$file" "$src/$name/"
    files+=("$file")
done <crossbuild/benchmarks.txt > "$src/$name/VERSIONS.txt"
(cd "$src/$name" && sha256sum -- "${files[@]}" VERSIONS.txt >SHA256SUMS.txt)
tar -cf "$dest/$name.tar" -C "$src" "$name"
