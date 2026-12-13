#!/usr/bin/env bash
set -euo pipefail

if [[ $# -gt 0 ]]; then
    case "$1" in
        -h|--help) echo "用法: $(basename "$0")（在 GCC 源码根目录获取构建依赖）"; exit 0;;
        *) echo "错误: 未知参数: $1" >&2; exit 1;;
    esac
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/lib.sh"

# 检查 download_prerequisites 文件是否存在
if [ ! -f "./contrib/download_prerequisites" ]; then
    echo "错误: ./contrib/download_prerequisites 文件不存在！"
    exit 1
fi

extract_pkg() {
    local key="$1"
    grep "^${key}=" ./contrib/download_prerequisites 2>/dev/null \
        | grep -oE "${key}-[0-9][0-9.a-z]*\.tar\.(gz|bz2|xz)" \
        | head -1 || true
}

for pkg in gmp mpfr mpc gettext isl; do
    archive=$(extract_pkg "$pkg")
    [[ -n "$archive" ]] || continue
    if [[ "$pkg" == isl ]]; then
        download_mirrored isl "$archive" "$archive"
    else
        download_mirrored gnu "$pkg/$archive" "$archive"
    fi
done

# 运行原始脚本（跳过下载）
echo "运行 ./contrib/download_prerequisites (跳过下载)..."
./contrib/download_prerequisites

echo "所有依赖已准备就绪且通过完整性检查！"
