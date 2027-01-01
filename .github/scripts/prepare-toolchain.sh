#!/usr/bin/env bash
# 仅 CI 负责安装 Ubuntu 依赖和传递后续步骤所需的环境变量。
set -euo pipefail
source ./lib.sh
init_network
target=${1:?缺少目标三元组}
if ./prepare-toolchain.sh --target "$target" > toolchain.txt; then
    dir="$PWD/cross-$target"
    prefix="$dir/bin/$target-"
    origin=latest-toolchain
else
    status=$?
    (( status == 2 )) || exit "$status"
    warn "latest-toolchain 缺少 cross-$target.tar.xz，使用 Ubuntu 工具链"
    case "$target" in
        x86_64-linux-gnu) packages=(gcc g++ libc6-dev) ;;
        i686-linux-gnu) debarch=i386 ;;
        aarch64-linux-gnu) debarch=arm64 ;;
        riscv64-linux-gnu) debarch=riscv64 ;;
        loongarch64-linux-gnu) debarch=loong64 ;;
        *) error "Ubuntu 回退不支持目标 $target" ;;
    esac
    if [[ $target != x86_64-linux-gnu ]]; then
        packages=("gcc-$target" "g++-$target" "libc6-dev-$debarch-cross")
    fi
    sudo apt-get install -y --no-install-recommends "${packages[@]}"
    origin=Ubuntu
    dir=
    prefix="/usr/bin/$target-"
    TOOLCHAIN_SOURCE="$origin" PATH="/usr/bin:$PATH" ./prepare-toolchain.sh --system --target "$target" > toolchain.txt
fi
cat toolchain.txt
printf 'CN=%s\nCROSS_PREFIX=%s\nTOOLCHAIN_DIR=%s\nTOOLCHAIN_SOURCE=%s\n' "$CN" "$prefix" "$dir" "$origin" >> "$GITHUB_ENV"
