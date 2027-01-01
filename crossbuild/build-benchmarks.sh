#!/usr/bin/env bash
# 逐个构建 benchmarks.txt 中的项目，保留各自的工作目录和独立归档。
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/package-lib.sh"
package_init benchmarks "$@"

package_benchmark() (
    local name="$pkg-$target" manifest="$pkgwork/logs-$target/build-manifest.json"
    root="$stage/$name"
    mkdir -p "$root/usr"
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
        cp -R "$pkgwork/install/usr/"{lib,include} "$root/usr/"
    else
        cp -R "$pkgwork/install/usr/bin" "$root/usr/"
        echo "$pkg" > "$root/NAME"
        install -m755 "$repo/crossbuild/run-benchmark.sh" "$root/run.sh"
    fi
    cp "$repo/crossbuild/BENCHMARKS.md" "$root/README.md"
    shopt -s nullglob
    for f in "$src"/{LICENSE*,COPYING*,NOTICE*}; do cp -R "$f" "$root/"; done
    case "$pkg" in
        dhrystone|whetstone|git|lmbench|sysbench)
            git -C "$src" archive --format=tar.gz --prefix=source/ "$(jq -er '.packages[-1].inputs.git_commit' "$manifest")" > "$root/source.tar.gz"
            cp "$repo/crossbuild/packages/$pkg/package.py" "$root/" ;;
        tree-sitter) cp "$src/lib/src/unicode/LICENSE" "$root/LICENSE-unicode" ;;
        sonic-cpp) cp -R "$src/licenses" "$root/" ;;
    esac
    case "$pkg" in
        lzbench|simdjson|sonic-cpp)
            echo '{"id":42,"data":[true,false,null],"name":"crossbuild"}' > "$root/sample.json" ;;
    esac
    tar -czf "$dest/$name.tar.gz" -C "$stage" "$name"
    cat "$root/VERSIONS.txt" >> "$dest/VERSIONS.txt"
)

bundle="benchmarks-$target"
dest="$stage/$bundle"
mkdir "$dest"
toolchain_versions "$prefix" "$origin" > "$dest/VERSIONS.txt"
mapfile -t packages < "$repo/crossbuild/benchmarks.txt"
for pkg in "${packages[@]}"; do
    pkgwork="$work/$pkg"
    "$repo/crossbuild/build.py" "$pkg" "${args[@]}" --static --work-dir "$pkgwork"
    package_benchmark
done
"$repo/release-checksums.sh" generate "$dest"
tar -cf "$stage/$bundle.tar" -C "$stage" "$bundle"
mv -f "$stage/$bundle.tar" "$out/"
ok "已生成 $out/$bundle.tar"
