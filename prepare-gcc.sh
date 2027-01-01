#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/lib.sh"

case ${1:-} in
    -h|--help)
        echo "用法: $(basename "$0") [--src-dir DIR]（默认当前目录，准备完成后复用 prereq_done 标记）"
        exit 0 ;;
    --src-dir)
        require_option_value "$@"
        cd -- "$2" || error "无法进入 GCC 源码目录: $2"
        shift 2 ;;
esac
(( $# == 0 )) || error "未知参数: $1"

[[ -f contrib/download_prerequisites ]] || error "未找到 GCC 的 contrib/download_prerequisites"
if [[ -f prereq_done ]]; then
    info "GCC 依赖已准备就绪"
    exit 0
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
touch prereq_done

echo "所有依赖已准备就绪且通过完整性检查！"
