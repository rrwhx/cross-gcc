#!/usr/bin/env bash
# 下载并解压滚动工具链，或检查已有工具链。标准输出只写实际版本。
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$repo/lib.sh"

usage() {
    cat <<'EOF'
用法: prepare-toolchain.sh --target TRIPLE [选项]
  --target TRIPLE     目标三元组，例如 riscv64-linux-gnu
  --work-dir DIR      解压到 DIR/cross-<目标>（默认当前目录，已有目录直接复用）
  --download-dir DIR  归档缓存根目录（默认 ./downloads/releases）
  --system            检查 PATH 中的 <目标>-gcc 和 ld，不下载、不安装
  -h, --help          显示帮助
版本信息写入标准输出。退出码 2 表示仓库中没有对应附件。
EOF
}
target=
work=$PWD
downloads=downloads/releases
system=false
while (( $# )); do
    case "$1" in
        --target) require_option_value "$@"; target=$2; shift 2 ;;
        --work-dir) require_option_value "$@"; work=$2; shift 2 ;;
        --download-dir) require_option_value "$@"; downloads=$2; shift 2 ;;
        --system) system=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) error "未知选项: $1" ;;
    esac
done
[[ $target =~ ^[a-zA-Z0-9_]+-[a-zA-Z0-9_.+-]+$ ]] || error "请指定有效的 --target"
if [[ $system == true ]]; then
    prefix="$target-"
    origin=${TOOLCHAIN_SOURCE:-system}
else
    name="cross-$target"
    dest="$work/$name"
    origin=local
    if [[ ! -d $dest ]]; then
        "$repo/download-releases.py" -r latest-toolchain -f "$name.tar.xz" -o "$downloads" >&2
        extract_source_archive "$downloads/latest-toolchain/$name.tar.xz" "$dest" >&2
        origin=latest-toolchain
    fi
    info "使用工具链目录: $dest" >&2
    prefix="$dest/bin/$target-"
fi
actual=$("${prefix}gcc" -dumpmachine) || error "无法运行 ${prefix}gcc"
[[ $actual == "$target" ]] || error "实际工具链目标 $actual 与 $target 不符"
toolchain_versions "$prefix" "$origin" || error "无法读取 $target 工具链版本"
