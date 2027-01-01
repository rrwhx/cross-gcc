#!/usr/bin/env bash
# 单独打包 Python，依赖库及其工具保留在构建目录中。
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/package-lib.sh"
package_init python "$@"

name="$package-$target"
root="$stage/$name"
manifest="$root/manifests/$target.json"
"$repo/crossbuild/build.py" "$package" "${args[@]}" --work-dir "$work" --manifest "$manifest"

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
toolchain_versions "$prefix" "$origin" > "$root/manifests/toolchain.txt"
cp "$repo/crossbuild/packages/python/check.py" "$root/"
jq -r '.packages[] | "\(.package) \(.version)", (.inputs.tzdata? | select(.) | "tzdata \(.version)")' \
    "$manifest" > "$root/VERSIONS.txt"
while IFS=$'\t' read -r dep src; do
    for doc in LICENSE LICENSE.txt COPYING COPYING.LIB; do
        if [[ -f "$src/$doc" ]]; then
            cp "$src/$doc" "$root/licenses/$dep-$doc"
        fi
    done
done < <(jq -r '.packages[] | [.package, .source_dir] | @tsv' "$manifest")

entry="$root/usr/bin/python3"
config="$root/usr/bin/python3-config"
[[ $("$config" --prefix) == "$root/usr" && -f $("$config" --configdir)/Makefile ]] \
    || error "python3-config 未正确定位运行包"
printf '#include <Python.h>\n' | "${prefix}gcc" -x c -fsyntax-only \
    -I"$root/usr/include/python$minor" -
# 静态版解释器和动态版的启动入口都必须能独立启动。
verify_static_binaries --require "$entry"
cmd=("$entry")
arch=$(qemu_arch_name "${target%%-*}")
host_arch=$(qemu_arch_name "$(uname -m)")
if [[ "$arch" != "$host_arch" ]]; then
    # QEMU User 未注册 binfmt_misc 时无法跨架构 exec，直接启动同包加载器。
    if [[ "$package" == python-dynamic ]]; then
        cmd=("$runtime"/ld-linux*.so.* --inhibit-cache --library-path "$runtime"
             --argv0 "$entry" "$runtime/python3")
    fi
    qemu=$(find_qemu_user "$arch" "$qemu_dir") || error "未找到 qemu-$arch"
    cmd=("$qemu" "${cmd[@]}")
fi
# -I 忽略外部 PYTHONPATH 和用户目录，验证归档自带的解释器与标准库。
timeout 180 "${cmd[@]}" -IB "$root/check.py"
publish_package "$name"
