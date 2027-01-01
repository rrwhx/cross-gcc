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
        ([.outputs[] | select(.path | contains("/usr/bin/"))] |
         length>0 and all(.[]; .elf.dynamic==false))
    ' "$manifest" >/dev/null
    src=$(jq -r '.packages[-1].source_dir' "$manifest")
    jq -r '.packages[] | [.package,.version,.target,.inputs.git_commit,.inputs.compiler,(.inputs.source_url // .inputs.git_url)] | @tsv' \
        "$manifest" > "$root/VERSIONS.txt"
    cp -R "$pkgwork/install/usr/bin" "$root/usr/"
    echo "$pkg" > "$root/NAME"
    install -m755 "$repo/crossbuild/run-benchmark.sh" "$root/run.sh"
    cp "$repo/crossbuild/BENCHMARKS.md" "$root/README.md"
    shopt -s nullglob
    for f in "$src"/{LICENSE*,COPYING*,NOTICE*}; do cp -R "$f" "$root/"; done
    case "$pkg" in
        dhrystone|whetstone|git|lmbench|sysbench)
            git -C "$src" archive --format=tar.gz --prefix=source/ "$(jq -er '.packages[-1].inputs.git_commit' "$manifest")" > "$root/source.tar.gz"
            cp "$repo/crossbuild/packages/$pkg/package.py" "$root/" ;;
        7zip|glibc-bench|fftw-bench)
            # 优先复用下载归档。只保留了解压缓存时，仍可从原始源码树打包。
            if [[ $pkg == 7zip ]]; then
                cp "$src/DOC/"{License,copying}.txt "$root/"
                archive="7zip-$(jq -r '.packages[-1].version' "$manifest").tar.gz"
            else
                archive=$(jq -er '.packages[-1].inputs.source_url | split("/")[-1]' "$manifest")
            fi
            cached="$repo/crossbuild/out/cache/downloads/$archive"
            if [[ -f $cached ]]; then
                cp "$cached" "$root/"
            else
                tar -czf "$root/source.tar.gz" -C "$src" .
            fi
            cp "$repo/crossbuild/packages/$pkg/package.py" "$root/"
            cp "$manifest" "$root/build-manifest.json" ;;
        sonic-cpp) cp -R "$src/licenses" "$root/" ;;
    esac
    case "$pkg" in
        lzbench|simdjson|sonic-cpp)
            echo '{"id":42,"data":[true,false,null],"name":"crossbuild"}' > "$root/sample.json" ;;
    esac
    # 对新增套件使用原生运行的短用例，交叉编译只验证 ELF。
    if [[ ${target%%-*} == "$(uname -m)" ]]; then
        case "$pkg" in
            fftw-bench|glibc-bench|isa-l-bench|openblas-bench|openssl-speed|7zip)
                timeout 120 "$root/run.sh" > "$pkgwork/smoke.log" 2>&1 || {
                    tail -n 15 "$pkgwork/smoke.log" >&2
                    error "$name 运行测试失败"
                } ;;
        esac
    fi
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
