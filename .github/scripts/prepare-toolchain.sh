#!/usr/bin/env bash
# 从仓库根目录运行，供程序包和内核工作流共用。
set -euo pipefail
source ./lib.sh
init_network

target="${1:?缺少目标三元组}"
archive="cross-$target.tar.xz"
url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/releases/download/latest-toolchain/$archive"
tmp=$(mktemp "$archive.part.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT
if status=$(curl -fsSL --connect-timeout 10 --speed-limit 10240 --speed-time 30 --retry 3 \
    -w '%{http_code}' -o "$tmp" "$url"); then
    mv "$tmp" "$archive"
    extract_source_archive "$archive" "cross-$target"
    prefix="$PWD/cross-$target/bin/$target-"
    toolchain=latest-toolchain
elif [[ "${2:-}" == --allow-ubuntu-i686 && "$target" == i686-linux-gnu && "$status" == 404 ]]; then
    # 仅内核工作流允许在首次发布 i686 工具链前使用系统交叉编译器。
    warn "尚无 $archive，使用 Ubuntu 的 i686 交叉工具链"
    sudo apt-get install -y --no-install-recommends gcc-i686-linux-gnu libc6-dev-i386-cross
    prefix="/usr/bin/$target-"
    toolchain=Ubuntu
else
    error "下载 $archive 失败 (HTTP $status)"
fi

# 从实际使用的工具链和目标头文件读取版本，避免滚动发布时读到另一批的版本说明。
[[ $("${prefix}gcc" -dumpmachine) == "$target" ]] || error "工具链目标与 $target 不符"
gcc_ver=$("${prefix}gcc" -dumpfullversion)
ld_ver=$("${prefix}ld" -v)
glibc_ver=$("${prefix}gcc" -dM -E -include features.h - </dev/null |
    awk '$2 == "__GLIBC__" { major = $3 }
         $2 == "__GLIBC_MINOR__" { minor = $3 }
         END { if (major == "" || minor == "") exit 1; print major "." minor }')
{
    echo "Toolchain      : $toolchain"
    echo "GCC            : $gcc_ver"
    echo "binutils       : ${ld_ver##* }"
    echo "glibc          : $glibc_ver"
} | tee toolchain.txt
printf 'CN=%s\nCROSS_PREFIX=%s\n' "$CN" "$prefix" >> "$GITHUB_ENV"
