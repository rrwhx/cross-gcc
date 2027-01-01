#!/usr/bin/env bash
# 只编译一次。按安装路径拆分命令行工具和开发文件，保留相同的构建清单。
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/package-lib.sh"
package_init programs "$@"

tools="tools-$target"
libs="libs-$target"
root="$stage/$tools"
manifest="$root/manifests/$target.json"
"$repo/crossbuild/build.py" --release --static "${args[@]}" --work-dir "$work" \
    --install-dir "$root" --manifest "$manifest"
toolchain_versions "$prefix" "$origin" > "$root/manifests/toolchain.txt"
mkdir -p "$stage/$libs/usr"
mv "$root/usr/"{include,lib} "$stage/$libs/usr/"
cp -a "$root/manifests" "$stage/$libs/"
# 部分包同时提供工具和库，两个包均附上游许可。
mkdir -p "$root/licenses"
shopt -s nullglob
while IFS=$'\t' read -r pkg src; do
    for file in "$src"/{LICENSE*,COPYING*,NOTICE*}; do
        [[ -f $file ]] || continue
        cp "$file" "$root/licenses/$pkg-${file##*/}"
    done
    if [[ $pkg == tree-sitter ]]; then
        cp "$src/lib/src/unicode/LICENSE" "$root/licenses/tree-sitter-unicode"
    fi
done < <(jq -r '.packages[] | [.package, .source_dir] | @tsv' "$manifest")
cp -a "$root/licenses" "$stage/$libs/"

"$repo/test/test-programs.sh" --target "$target" --install-dir "$root"
# 使用拆分后的头文件和静态库实链，避免将缺失的目标库误当成系统库。
usr="$stage/$libs/usr"
"${prefix}gcc" -static -I"$usr/include" -x c - -x none \
    "$usr/lib/libtree-sitter.a" "$usr/lib/libz.a" -lm -o "$stage/check-libs" <<'EOF'
#include <tree_sitter/api.h>
#include <zlib.h>
int main(void) {
    TSParser *p = ts_parser_new();
    if (!p) return 1;
    ts_parser_delete(p);
    return zlibVersion() == 0;
}
EOF
if [[ ${target%%-*} == "$(uname -m)" ]]; then "$stage/check-libs"; fi
publish_package "$tools"
publish_package "$libs"
