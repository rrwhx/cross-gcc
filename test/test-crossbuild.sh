#!/usr/bin/env bash
# 在独立目录实编译，检查指定版本与默认静态库能否被同一个程序使用。
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/lib.sh"
target=
toolchain=
qemu_dir=${QEMU_DIR:-}
usage() {
    cat <<EOF
用法: test-crossbuild.sh [--target TRIPLE] [--toolchain DIR] [--qemu-dir DIR] [-j N]
默认使用本机 GCC。交叉运行时使用指定目录或 PATH 中的 QEMU User。
  -j, --jobs N  并行编译线程数（默认 $JOBS）
  -h, --help    显示帮助
EOF
}
while (( $# )); do
    case $1 in
        --target) require_option_value "$@"; target=$2; shift 2 ;;
        --toolchain) require_option_value "$@"; toolchain=$2; shift 2 ;;
        --qemu-dir) require_option_value "$@"; qemu_dir=$2; shift 2 ;;
        -j|--jobs) require_option_value "$@"; JOBS=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) error "未知选项: $1" ;;
    esac
done
require_positive_integer JOBS "$JOBS"
work=$(mktemp -d)
trap 'assert_safe_to_delete "$work" && rm -rf -- "$work"' EXIT
args=()
cc=gcc
if [[ -n $target ]]; then
    args+=(--target "$target")
    if [[ -n $toolchain ]]; then
        args+=(--toolchain "$toolchain")
        cc="$toolchain/bin/$target-gcc"
    elif [[ $target != "$(gcc -dumpmachine)" ]]; then
        cc="$target-gcc"
    fi
elif [[ -n $toolchain ]]; then
    error "--toolchain 需要配合 --target"
fi
"$repo/crossbuild/build.py" zlib@1.3.1 jemalloc "${args[@]}" --work-dir "$work" -j "$JOBS"
root="$work/install/usr"
cat > "$work/check.c" <<'EOF'
#include <jemalloc/jemalloc.h>
#include <string.h>
#include <zlib.h>
int main(void) {
    const char *version;
    size_t size = sizeof(version);
    return mallctl("version", &version, &size, NULL, 0) || strcmp(zlibVersion(), "1.3.1");
}
EOF
"$cc" -static -I"$root/include" "$work/check.c" \
  "$root/lib/libjemalloc.a" "$root/lib/libz.a" -lm -pthread -ldl -o "$work/check"
runner=()
arch=$(qemu_arch_name "${target%%-*}")
if [[ -n $arch && $arch != "$(qemu_arch_name "$(uname -m)")" ]]; then
    qemu=$(find_qemu_user "$arch" "$qemu_dir") || error "未找到 qemu-$arch"
    runner=("$qemu")
fi
"${runner[@]}" "$work/check"
ok "zlib 版本覆盖和 jemalloc 静态链接测试通过"
