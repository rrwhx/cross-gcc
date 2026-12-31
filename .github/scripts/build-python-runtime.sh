#!/usr/bin/env bash
# 单独打包 Python，依赖库及其工具保留在构建目录中。
set -euo pipefail
source ./lib.sh

target=${1:?缺少目标三元组}
root="python-$target"
work="$RUNNER_TEMP/$root"
manifest="$root/manifests/$target.json"

./crossbuild/build.py --only python --target "$target" --toolchain-dir "./cross-$target" \
    --static --strip --work-dir "$work" --manifest "$manifest" --jobs "$JOBS"

version=$(jq -er '.packages[] | select(.package=="python" and .success) | .version' "$manifest")
minor=${version%.*}
mkdir -p "$root/usr/bin" "$root/usr/lib" "$root/usr/share" "$root/licenses"
cp "$work/install/usr/bin/python3" "$root/usr/bin/"
cp -R "$work/install/usr/lib/python$minor" "$root/usr/lib/"
cp -R "$work/install/usr/share/ca-certificates" "$root/usr/share/"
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

verify_static_binaries --require "$root/usr/bin/python3"
runner=()
arch=$(qemu_arch_name "${target%%-*}")
host_arch=$(qemu_arch_name "$(uname -m)")
if [[ "$arch" != "$host_arch" ]]; then
    runner=("${QEMU_DIR:+$QEMU_DIR/}qemu-$arch")
fi
# -I 忽略外部 PYTHONPATH 和用户目录，验证归档自带的解释器与标准库。
timeout 180 "${runner[@]}" "$root/usr/bin/python3" -IB "$root/check.py"
tar -czf "$root.tar.gz" "$root"
