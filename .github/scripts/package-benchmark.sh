#!/usr/bin/env bash
# 从独立工作目录的清单打包，避免夹带其他程序和宿主路径。
set -euo pipefail
pkg=$1 target=$2 work=$3 dest=$4
grep -Fxq "$pkg" crossbuild/benchmarks.txt
manifest="$work/logs-$target/build-manifest.json"
name="$pkg-$target"
source ./lib.sh
stage=$(mktemp -d)
trap 'assert_safe_to_delete "$stage"; rm -rf -- "$stage"' EXIT
root="$stage/$name"
mkdir -p "$root/usr" "$dest"
jq -e --arg p "$pkg" --arg t "$target" '
    .packages[-1] | .success and .package==$p and .target==$t and
    .link_type=="static" and (.outputs|length>0) and
    ($p=="tree-sitter" or
     ([.outputs[] | select(.path | contains("/usr/bin/"))] |
      length>0 and all(.[]; .elf.dynamic==false)))
' "$manifest" >/dev/null
src=$(jq -r '.packages[-1].source_dir' "$manifest")
jq -r '.packages[] | [.package,.version,.target,.inputs.git_commit,.inputs.compiler] | @tsv' \
    "$manifest" > "$root/VERSIONS.txt"
if [[ $pkg == tree-sitter ]]; then
    cp -R "$work/install/usr/"{lib,include} "$root/usr/"
else
    cp -R "$work/install/usr/bin" "$root/usr/"
    echo "$pkg" > "$root/NAME"
    install -m755 crossbuild/run-benchmark.sh "$root/run.sh"
fi
cp crossbuild/BENCHMARKS.md "$root/README.md"
shopt -s nullglob
for f in "$src"/{LICENSE*,COPYING*,NOTICE*}; do cp -R "$f" "$root/"; done
case "$pkg" in
    dhrystone|whetstone|git|lmbench|sysbench)
        git -C "$src" archive --format=tar.gz --prefix=source/ "$(jq -er '.packages[-1].inputs.git_commit' "$manifest")" > "$root/source.tar.gz"
        cp "crossbuild/packages/$pkg/package.py" "$root/" ;;
    tree-sitter) cp "$src/lib/src/unicode/LICENSE" "$root/LICENSE-unicode" ;;
    sonic-cpp) cp -R "$src/licenses" "$root/" ;;
esac
case "$pkg" in
    lzbench|simdjson|sonic-cpp)
        echo '{"id":42,"data":[true,false,null],"name":"crossbuild"}' > "$root/sample.json" ;;
esac
tar -czf "$dest/$name.tar.gz" -C "$stage" "$name"
