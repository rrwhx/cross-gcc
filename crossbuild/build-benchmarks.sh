#!/usr/bin/env bash
# 逐个构建并安装到 benchmarks/<项目>/，整套归档只需解压一次。
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/package-lib.sh"
package_init benchmarks "$@"

package_benchmark() (
    local manifest="$pkgwork/logs-$target/build-manifest.json"
    root="$dest/benchmarks/$pkg"
    mkdir -p "$root/usr"
    jq -e --arg p "$pkg" --arg t "$target" '
        .packages[-1] | .success and .package==$p and .target==$t and
        .link_type=="static" and (.outputs|length>0) and
        (if $p=="unixbench" then
             [.outputs[] | select(.elf and (.path | contains("/usr/libexec/unixbench/bin/")))] |
             length==18 and all(.[]; .elf.dynamic==false)
         elif $p=="fio" then
             any(.outputs[]; (.path | endswith("/usr/bin/fio")) and .elf.dynamic==false)
         else
             [.outputs[] | select(.path | contains("/usr/bin/"))] |
             length>0 and all(.[]; .elf.dynamic==false)
         end)
    ' "$manifest" >/dev/null
    src=$(jq -r '.packages[-1].source_dir' "$manifest")
    jq -r '.packages[] | [.package,.version,.target,.inputs.git_commit,.inputs.compiler,((.inputs.source_url | select(length>0)) // .inputs.git_url)] | @tsv' \
        "$manifest" > "$root/VERSIONS.txt"
    # fio 的完整安装还含绘图和分析脚本，基准包只需独立的静态程序。
    if [[ $pkg == fio ]]; then
        install -Dm755 "$pkgwork/install/usr/bin/fio" "$root/usr/bin/fio"
    else
        cp -R "$pkgwork/install/usr/bin" "$root/usr/"
    fi
    echo "$pkg" > "$root/NAME"
    runner="$repo/crossbuild/packages/$pkg/run.sh"
    [[ -f $runner ]] || runner="$repo/crossbuild/run-benchmark.sh"
    install -m755 "$runner" "$root/run.sh"
    cp "$repo/crossbuild/BENCHMARKS.md" "$root/README.md"
    shopt -s nullglob
    for f in "$src"/{LICENSE*,COPYING*,NOTICE*}; do cp -R "$f" "$root/"; done
    case "$pkg" in
        dhrystone|whetstone|unixbench|git|lmbench|sysbench|fio|netperf|stream)
            git -C "$src" archive --format=tar.gz --prefix=source/ "$(jq -er '.packages[-1].inputs.git_commit' "$manifest")" > "$root/source.tar.gz"
            cp "$repo/crossbuild/packages/$pkg/package.py" "$root/" ;;
        7zip|glibc-bench|fftw-bench|redis|hackbench|iozone)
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
        unixbench) cp -R "$pkgwork/install/usr/libexec" "$root/usr/" ;;
        redis) cp "$src/REDISCONTRIBUTIONS.txt" "$root/" ;;
        iozone) cp "$src/docs/License.txt" "$root/" ;;
        lzbench|simdjson|sonic-cpp)
            echo '{"id":42,"data":[true,false,null],"name":"crossbuild"}' > "$root/sample.json" ;;
    esac
    # 原生运行短用例，交叉编译只验证 ELF。
    if [[ ${target%%-*} == "$(uname -m)" ]]; then
        if [[ $pkg == unixbench ]]; then
            # 避免把临时文件和成绩打包。
            export UB_TMPDIR="$pkgwork/tmp" UB_RESULTDIR="$pkgwork/results"
        fi
        case "$pkg" in
            fftw-bench|glibc-bench|isa-l-bench|openblas-bench|openssl-speed|7zip|redis|unixbench|\
            fio|hackbench|iozone|netperf|sqlite-bench|stream)
                (cd "$pkgwork" && timeout 120 "$root/run.sh") > "$pkgwork/smoke.log" 2>&1 || {
                    tail -n 15 "$pkgwork/smoke.log" >&2
                    error "$pkg-$target 运行测试失败"
                } ;;
        esac
    fi
    # 校验路径相对于项目目录，下载单项后仍可直接核对。
    (cd "$root" && find . -type f ! -path ./SHA256SUMS.txt -print0 |
        LC_ALL=C sort -z | xargs -0 sha256sum -- > SHA256SUMS.txt)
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
publish_package "$bundle"
