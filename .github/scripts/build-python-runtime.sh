#!/usr/bin/env bash
# 单独打包 Python，依赖库及其工具保留在构建目录中。
set -euo pipefail
source ./lib.sh

target=${1:?缺少目标三元组}
package=${2:-python}
case "$package" in
    python|python-dynamic) ;;
    *) error "未知 Python 包: $package" ;;
esac
root="$package-$target"
work="$RUNNER_TEMP/$root"
manifest="$root/manifests/$target.json"

./crossbuild/build.py --only "$package" --target "$target" --toolchain-dir "./cross-$target" \
    --strip --work-dir "$work" --manifest "$manifest" --jobs "$JOBS"

version=$(jq -er --arg pkg "$package" '.packages[] | select(.package==$pkg and .success) | .version' "$manifest")
minor=${version%.*}
mkdir -p "$root/usr/bin" "$root/usr/include" "$root/usr/lib" "$root/usr/share" "$root/licenses"
cp "$work/install/usr/bin/python3" "$work/install/usr/bin/python3-config" "$root/usr/bin/"
cp -R "$work/install/usr/include/python$minor" "$root/usr/include/"
cp -R "$work/install/usr/lib/python$minor" "$root/usr/lib/"
cp -R "$work/install/usr/share/ca-certificates" "$root/usr/share/"
runtime="$root/usr/lib/python-runtime"
if [[ "$package" == python-dynamic ]]; then
    cp -R "$work/install/usr/lib/python-runtime" "$root/usr/lib/"
    # Ubuntu 构建机提供 glibc 和 GCC 运行库所用的许可文本。
    for doc in /usr/share/common-licenses/{LGPL-2.1,GPL-3} /usr/share/doc/libgcc-s1/copyright; do
        if [[ -f "$doc" ]]; then
            cp "$doc" "$root/licenses/runtime-${doc##*/}"
        fi
    done
fi
cp toolchain.txt "$root/manifests/"
cp crossbuild/packages/python/check.py "$root/"
jq -r '.packages[] | "\(.package) \(.version)", (.inputs.tzdata? | select(.) | "tzdata \(.version)")' \
    "$manifest" > "$root/VERSIONS.txt"
while IFS=$'\t' read -r name src; do
    for doc in LICENSE LICENSE.txt COPYING COPYING.LIB; do
        if [[ -f "$src/$doc" ]]; then
            cp "$src/$doc" "$root/licenses/$name-$doc"
        fi
    done
done < <(jq -r '.packages[] | [.package, .source_dir] | @tsv' "$manifest")

entry="$root/usr/bin/python3"
config="$root/usr/bin/python3-config"
[[ $("$config" --prefix) == "$PWD/$root/usr" && -f $("$config" --configdir)/Makefile ]] \
    || error "python3-config 未正确定位运行包"
printf '#include <Python.h>\n' | "./cross-$target/bin/$target-gcc" -x c -fsyntax-only \
    -I"$root/usr/include/python$minor" -
# 静态版解释器和动态版的启动入口都必须能独立启动。
verify_static_binaries --require "$entry"
cmd=("$entry")
arch=$(qemu_arch_name "${target%%-*}")
host_arch=$(qemu_arch_name "$(uname -m)")
if [[ "$arch" != "$host_arch" ]]; then
    # QEMU User 未注册 binfmt_misc 时无法跨架构 exec，直接启动同包加载器。
    if [[ "$package" == python-dynamic ]]; then
        cmd=("$runtime"/ld-linux*.so.* --inhibit-cache --library-path "$PWD/$runtime"
             --argv0 "$PWD/$entry" "$runtime/python3")
    fi
    cmd=("${QEMU_DIR:+$QEMU_DIR/}qemu-$arch" "${cmd[@]}")
fi
# -I 忽略外部 PYTHONPATH 和用户目录，验证归档自带的解释器与标准库。
timeout 180 "${cmd[@]}" -IB "$root/check.py"
tar -czf "$root.tar.gz" "$root"
